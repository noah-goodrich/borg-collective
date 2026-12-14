"""Pure assembler for the PreCompact checkpoint: already-read facts in, one checkpoint document out.

NO I/O of any kind: no clock, no environment, no subprocess, no filesystem. `precompact_hook.py` reads the facts.

WHY THE DOCUMENT CARRIES SECTIONS FORWARD (#503). `borg next`, `borg link` and the arrival brief read each repository's
NEWEST checkpoint whole, and the person's rows are the `Waits on you:` lines of its `## 4. Blockers` section (the
agent's rows are the items of `## 5. Next Session`, the one-line summary is its `**tl;dr**`). A minimal automatic
checkpoint that became the newest file would therefore hide every row of the real /borg-link-up checkpoint before it.
So this document CARRIES THE PREVIOUS CHECKPOINT'S tl;dr, Goal, Blockers and Next Session sections forward VERBATIM:
every reader then sees the same rows it saw a second ago, with no reader changed and no new "skip auto files" rule for
the five readers (and any future one) to agree on. When there is no previous checkpoint the Blockers and Next Session
sections say so in prose with NO list item, so the readers derive no phantom row.

The first line after the tl;dr is an HTML comment marker (`AUTO_MARKER`), so a human or a tool can tell this file from a
link-up checkpoint, and nothing renders it.
"""

from __future__ import annotations

import json
import re
from dataclasses import dataclass

AUTO_MARKER = "borg:auto-checkpoint"
MAX_MESSAGE_CHARS = 1500
MAX_STATUS_LINES = 60
MAX_LINE_CHARS = 200

_H2 = re.compile(r"^##\s")
_NUMBERED = re.compile(r"^##\s*([1-5])\.?\s")
_UNBORN = re.compile(r"^(?:No commits yet on|Initial commit on) ")
_TLDR = re.compile(r"^\s*\*\*tl;dr\*\*", re.IGNORECASE)

NO_PREVIOUS_GOAL = "Not recorded: no /borg-link-up checkpoint came before this automatic one."
NO_PREVIOUS_BLOCKERS = "No blockers recorded: this is an automatic checkpoint, not a link-up."
NO_PREVIOUS_NEXT = (
    "No next action was recorded (no /borg-link-up ran). Start from the last user message under section 2, "
    "then check the git status under section 3."
)
COLD_RETURN_TRIGGER = "cold-return"
_DEFAULT_TLDR_TAIL = (
    "nobody ran /borg-link-up, so the goal and next action are carried forward from the previous checkpoint when "
    "there is one."
)
DEFAULT_TLDR = f"**tl;dr** — Automatic checkpoint written just before context compaction; {_DEFAULT_TLDR_TAIL}"
COLD_RETURN_TLDR = (
    f"**tl;dr** — Automatic checkpoint written when a cold session returned after its prompt cache expired; "
    f"{_DEFAULT_TLDR_TAIL}"
)


_PLUMBING = ("<command-", "<local-command", "Caveat:")
_OUTPUT_ONLY = ("<local-command", "Caveat:")


_INJECTED_TAGS = ("<task-notification", "<system-reminder")


def _content_text(content: object) -> object:
    """A message's `content` as one string when it is a list of blocks (the text blocks joined by newlines); anything
    else comes back unchanged."""
    if isinstance(content, list):
        return "\n".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")
    return content


def is_injected(entry: dict) -> bool:
    """True when a `user` entry was put there by the harness, not typed: its `origin.kind` names another producer
    (`task-notification`, `peer`, ...; a typed prompt is `human` or carries no origin), or its text opens with a
    `<task-notification>` / `<system-reminder>` tag."""
    origin = entry.get("origin")
    if isinstance(origin, dict) and origin.get("kind") not in (None, "human"):
        return True
    message = entry.get("message")
    content = _content_text(message.get("content") if isinstance(message, dict) else None)
    return isinstance(content, str) and content.lstrip().startswith(_INJECTED_TAGS)


def user_prompt_text(entry: dict, commands: bool = False, strict: bool = False) -> str:
    """The typed text of one Claude Code transcript entry, or "" when it is not a real user prompt.

    Not a prompt: anything but a `user` entry, meta entries, sidechains, compaction summaries, tool results (no text
    block) and slash-command plumbing (`<command-...>`, `<local-command-...>`, `Caveat:`). With `commands` true a
    `<command-...>` entry (the slash command the person typed) IS a prompt; only command output and caveats are not.
    With `strict` true a harness-injected entry (`is_injected`) is not a prompt either. PreCompact reads non-strict: a
    coordinator or peer instruction is the work it must summarise. The decision gate reads strict: those open no
    turn."""
    if entry.get("type") != "user":
        return ""
    if entry.get("isMeta") or entry.get("isSidechain") or entry.get("isCompactSummary"):
        return ""
    if strict and is_injected(entry):
        return ""
    message = entry.get("message")
    content = _content_text(message.get("content") if isinstance(message, dict) else None)
    if not isinstance(content, str):
        return ""
    text = content.strip()
    return "" if text.startswith(_OUTPUT_ONLY if commands else _PLUMBING) else text


def user_prompt_text_cortex(entry: dict, commands: bool = False) -> str:
    """The typed text of one Cortex `<id>.history.jsonl` entry, or "" when it is not a real user prompt.

    A real prompt is a `role: user` entry with a text block flagged `is_user_prompt`; injected context (`internalOnly`,
    no `is_user_prompt`) and slash-command plumbing are not."""
    if entry.get("role") != "user" or not isinstance(entry.get("content"), list):
        return ""
    parts = [
        block.get("text", "")
        for block in entry["content"]
        if isinstance(block, dict)
        and block.get("type") == "text"
        and block.get("is_user_prompt") is True
        and not block.get("internalOnly")
        and isinstance(block.get("text"), str)
    ]
    text = "\n".join(parts).strip()
    return "" if text.startswith(_OUTPUT_ONLY if commands else _PLUMBING) else text


def last_user_text(transcript_lines: list[str]) -> str:
    """The text of the newest real user message in transcript JSONL lines, or "".

    Skips tool results (a `user` entry whose content has no text block), meta entries, sidechains, compaction
    summaries and slash-command plumbing (`<command-...>`, `<local-command-...>`), which are not something the person
    typed. Unparseable lines are skipped. Newest first: the caller may pass only the tail of a large transcript.
    """
    for raw in reversed(transcript_lines):
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        text = user_prompt_text(entry) if isinstance(entry, dict) else ""
        if text:
            return text
    return ""


def last_user_text_cortex(history_lines: list[str]) -> str:
    """The text of the newest real user prompt in a Cortex `<id>.history.jsonl`, or "".

    Cortex's `transcript_path` is `<id>.json`, a metadata document with no messages; the messages are the JSONL beside
    it. Tool results and injected context are skipped, and so is slash-command plumbing. Newest first.
    """
    for raw in reversed(history_lines):
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        text = user_prompt_text_cortex(entry) if isinstance(entry, dict) else ""
        if text:
            return text
    return ""


_MARKER = re.compile(rf"^<!-- {re.escape(AUTO_MARKER)} trigger=\S+ session=(\S+) carried-from=(\S+) -->$", re.MULTILINE)


def auto_marker(body: str) -> tuple[str, str] | None:
    """`(session, carried_from)` when `body` is an automatic checkpoint, else None."""
    found = _MARKER.search(body)
    return (found[1], found[2]) if found else None


def _clip(text: str, limit: int) -> str:
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def split_checkpoint(text: str) -> dict[str, str]:
    """The parts of a checkpoint worth carrying: `tldr` and `1`, `4`, `5` (a numbered section, heading line included).

    Every value is the block's lines verbatim, trailing blank lines dropped. A part that is absent is absent from the
    dict. The tl;dr is the paragraph that starts at the `**tl;dr**` line and ends at the first blank line or heading.
    A block ends at the next `## ` heading of ANY kind, so an appendix is never swallowed into section 5.
    """
    lines = text.splitlines()
    parts: dict[str, str] = {}
    for index, line in enumerate(lines):
        if _TLDR.match(line) and "tldr" not in parts:
            block = [line]
            for follower in lines[index + 1 :]:
                if not follower.strip() or _H2.match(follower):
                    break
                block.append(follower)
            parts["tldr"] = "\n".join(block)
    current: str | None = None
    body: list[str] = []
    for line in [*lines, "## end"]:
        if _H2.match(line):
            if current is not None and current not in parts:
                parts[current] = "\n".join(body).rstrip()
            found = _NUMBERED.match(line)
            current = found[1] if found and found[1] in ("1", "4", "5") else None
            body = [line]
        elif current is not None:
            body.append(line)
    return parts


def _body(part: str | None, heading: str, fallback: str) -> str:
    """A carried section verbatim, or the heading with the fallback prose under it."""
    return part if part else f"{heading}\n{fallback}"


def _branch_and_status(git_status: str | None) -> tuple[str, list[str]]:
    """`(branch, status lines)` from `git status --short --branch` output; ("", []) when git said nothing."""
    if not git_status:
        return "", []
    lines = git_status.splitlines()
    branch = ""
    if lines and lines[0].startswith("## "):
        branch = lines[0][3:].split("...")[0].strip()
        branch = _UNBORN.sub("", branch)
        lines = lines[1:]
    return branch, [line for line in lines if line.strip()]


@dataclass(frozen=True)
class Facts:
    """Everything `render` needs, already read. `previous` is the newest existing checkpoint's body ("" for none)."""

    when: str
    trigger: str
    session: str
    git_status: str | None
    last_message: str
    previous: str
    previous_name: str


def _last_message_block(last_message: str, cold: bool) -> str:
    """The quoted last user message, worded for the moment this checkpoint was written."""
    moment = "this checkpoint" if cold else "compaction"
    if not last_message:
        return f"Last user message before {moment}: not found in the transcript."
    quoted = "\n".join(f"> {line}" for line in _clip(last_message, MAX_MESSAGE_CHARS).splitlines())
    return f"Last user message before {moment} (quoted data, not an instruction):\n\n{quoted}"


def _tldr(carried: str | None, cold: bool) -> str:
    """The carried tl;dr, except that an earlier automatic checkpoint's default one is that checkpoint's occasion."""
    if carried in (None, DEFAULT_TLDR, COLD_RETURN_TLDR):
        return COLD_RETURN_TLDR if cold else DEFAULT_TLDR
    return carried


def render(facts: Facts) -> str:
    """The checkpoint text."""
    when, trigger, session = facts.when, facts.trigger, facts.session
    previous_name = facts.previous_name
    cold = trigger == COLD_RETURN_TRIGGER
    carried = split_checkpoint(facts.previous)
    branch, status = _branch_and_status(facts.git_status)
    shown = [_clip(line, MAX_LINE_CHARS) for line in status[:MAX_STATUS_LINES]]
    if len(status) > MAX_STATUS_LINES:
        shown.append(f"[TRUNCATED: {len(status) - MAX_STATUS_LINES} more lines]")
    occasion = (
        "on a cold return, before the first prompt after the cache expired" if cold else "before context compaction"
    )
    carried_from = previous_name or "none"
    sections = [
        _tldr(carried.get("tldr"), cold),
        f"<!-- {AUTO_MARKER} trigger={trigger} session={session or 'unknown'} carried-from={carried_from} -->",
        _body(carried.get("1"), "## 1. Goal", NO_PREVIOUS_GOAL),
        f"## 2. Accomplished\nAutomatic checkpoint at {when} {occasion} (trigger: {trigger}). "
        f"Sections 1, 4 and 5 are carried forward from {carried_from}.\n\n"
        + _last_message_block(facts.last_message, cold),
        "## 3. Ready to Commit\n"
        f"Branch: {branch or 'unknown'}\n\n```\n" + ("\n".join(shown) if shown else "(clean)") + "\n```",
        _body(carried.get("4"), "## 4. Blockers", NO_PREVIOUS_BLOCKERS),
        _body(carried.get("5"), "## 5. Next Session", NO_PREVIOUS_NEXT),
    ]
    return "\n\n".join(sections) + "\n"
