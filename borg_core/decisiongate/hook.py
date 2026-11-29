"""The impure half of the decision gate: `hooks/borg-decision-gate.sh` runs `python3 -m` on this as a Stop hook.

Reads the Stop payload on stdin, reads the turn out of the transcript, and prints `{"decision": "block", "reason": ...}`
when the turn's final assistant message asks Noah to decide (`core.asks_for_decision`) and the turn made no
AskUserQuestion call. Otherwise it prints nothing.

THE TURN is everything after the last real user prompt. Claude Code's transcript is JSONL of `{"type": "user" |
"assistant", "message": {"content": str | [blocks]}}`; Cortex's `transcript_path` is `<id>.json`, a metadata document
with no messages, so its messages are read from `<id>.history.jsonl` beside it (`{"role", "content": [blocks]}`, a
prompt flagged `is_user_prompt`, tool calls as `{"type": "tool_use", "tool_use": {"name": ...}}`).

NEVER BLOCKS TWICE: a payload with `stop_hook_active` true is the model's answer to our own block, so it passes.
FAILS OPEN: no transcript, a transcript that cannot be read, a crash, all print nothing and exit 0. A plugin hook fires
in every session on the machine, so the scope is every session, Queen and repository alike.
"""

from __future__ import annotations

import json
import os
import re
from typing import Any

from borg_core.checkpoint import precompact
from borg_core.decisiongate import core

TAIL_BYTES = 2 * 1024 * 1024
_BOARD_PAINT = re.compile(r"(?:^|<command-name>)\s*/(?:borg-collective:)?borg-link(?:-up)?(?![-\w])", re.MULTILINE)
_BOARD_SKILL = re.compile(r"^(?:borg-collective:)?borg-link(?:-up)?(?:\s|$)")


def _split(text: str) -> list[str]:
    return text.splitlines()


def _tail_lines(path: str) -> list[str]:
    """The last `TAIL_BYTES` of a file as lines, the first (possibly cut) line dropped."""
    with open(path, "rb") as handle:
        size = handle.seek(0, os.SEEK_END)
        handle.seek(max(0, size - TAIL_BYTES))
        raw = handle.read().decode("utf-8", errors="replace")
    lines = _split(raw)
    return lines[1:] if size > TAIL_BYTES else lines


def _blocks(content: Any) -> list[dict[str, Any]]:
    if isinstance(content, str):
        return [{"type": "text", "text": content}]
    return [block for block in content if isinstance(block, dict)] if isinstance(content, list) else []


def _tool_name(block: dict[str, Any]) -> str:
    if block.get("type") != "tool_use":
        return ""
    inner = block.get("tool_use")
    name = inner.get("name") if isinstance(inner, dict) else block.get("name")
    return name if isinstance(name, str) else ""


def _skill_name(block: dict[str, Any]) -> str:
    """The skill a skill tool call invokes, else ''. Claude Code sends `Skill` with `input.skill`; Cortex sends `skill`
    with `input.command`."""
    if _tool_name(block) not in ("Skill", "skill"):
        return ""
    inner = block.get("tool_use")
    args = (inner.get("input") if isinstance(inner, dict) else None) or block.get("input")
    if not isinstance(args, dict):
        return ""
    skill = args.get("skill") or args.get("command")
    return skill.strip() if isinstance(skill, str) else ""


def _is_board_paint(prompt: str, skills: set[str]) -> bool:
    """True when the turn is a /borg-link paint or a /borg-link-up save: the prompt is the command or the turn
    invoked the skill. Link-up stores cards and borg-link asks them, so neither final message is a request."""
    return bool(_BOARD_PAINT.search(prompt)) or any(_BOARD_SKILL.search(name) for name in skills)


def _event(entry: dict[str, Any]) -> tuple[str, str, set[str]] | None:
    """`(kind, text, tool names)` of one transcript entry, kind `prompt` | `result` | `assistant`; None to skip."""
    nested = entry.get("message")
    message: dict[str, Any] = nested if isinstance(nested, dict) else entry
    role = message.get("role") or entry.get("type")
    blocks = _blocks(message.get("content"))
    if role == "assistant":
        text = "\n".join(b["text"] for b in blocks if b.get("type") == "text" and isinstance(b.get("text"), str))
        names = {n for n in map(_tool_name, blocks) if n}
        return "assistant", text, names | {f"skill:{n}" for n in map(_skill_name, blocks) if n}
    if role != "user" or entry.get("isMeta"):
        return None
    if any(b.get("type") == "tool_result" for b in blocks):
        return "result", "", set()
    if "message" in entry:
        text = precompact.user_prompt_text(entry, commands=True)
    else:
        text = precompact.user_prompt_text_cortex(entry, commands=True)
    return ("prompt", text, set()) if text else None


def read_turn(lines: list[str]) -> tuple[str, bool]:
    """`(final assistant message, whether the turn needs no gate)` from transcript lines of either format.

    The second item is True when the turn called AskUserQuestion or is a /borg-link board paint, whose plain line
    restates the page's Waits on you list by design."""
    events: list[tuple[str, str, set[str]]] = []
    for raw in lines:
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        event = _event(entry) if isinstance(entry, dict) else None
        if event:
            events.append(event)
    last_prompt = max((i for i, event in enumerate(events) if event[0] == "prompt"), default=-1)
    turn = events[last_prompt + 1 :]
    prompt = events[last_prompt][1] if last_prompt >= 0 else ""
    skills = {name[len("skill:") :] for event in turn for name in event[2] if name.startswith("skill:")}
    asked = any(event[2] & core.ASK_TOOL_NAMES for event in turn) or _is_board_paint(prompt, skills)
    tail: list[str] = []
    for kind, text, _ in reversed(turn):
        if kind != "assistant":
            break
        tail.append(text)
    return "\n".join(reversed([t for t in tail if t])), asked


def _transcript_lines(path: str) -> list[str]:
    if path.endswith(".json"):
        path = path[: -len(".json")] + ".history.jsonl"
    return _tail_lines(path)


def verdict(payload: dict[str, Any]) -> dict[str, str] | None:
    """The block decision for one Stop payload, or None to let the turn end."""
    if payload.get("stop_hook_active"):
        return None
    transcript = payload.get("transcript_path")
    if not isinstance(transcript, str) or not transcript:
        return None
    try:
        message, asked = read_turn(_transcript_lines(transcript))
    except OSError:
        return None
    given = payload.get("last_assistant_message")
    if isinstance(given, str) and given.strip():
        message = given
    if asked or not message or not core.asks_for_decision(message):
        return None
    return {"decision": "block", "reason": core.reason()}


def main() -> None:
    """Read the Stop payload from stdin and print the block decision, if any. Exit 0 whatever happens."""
    if os.environ.get("BORG_NO_SESSION_HOOKS") == "1" or os.environ.get("BORG_DECISION_GATE") == "0":
        return
    try:
        with open(0, encoding="utf-8", errors="replace", closefd=False) as handle:
            payload = json.loads(handle.read() or "{}")
        result = verdict(payload) if isinstance(payload, dict) else None
        if result:
            print(json.dumps(result))
    # JUSTIFICATION: a Stop hook that raises must not disturb the session; the fail-open contract is the point.
    except Exception:  # pylint: disable=broad-exception-caught
        return


if __name__ == "__main__":
    main()
