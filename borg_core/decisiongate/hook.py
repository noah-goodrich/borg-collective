"""The impure half of the decision gate: `hooks/borg-decision-gate.sh` runs `python3 -m` on this as a Stop hook.

Reads the Stop payload on stdin, reads the turn out of the transcript, and prints `{"decision": "block", "reason": ...}`
when the turn's final assistant message asks Noah to decide (`core.asks_for_decision`) and the turn made no
AskUserQuestion call. Otherwise it prints nothing.

EXEMPT: a turn that called AskUserQuestion, and a /borg-link paint (the prompt `/borg-link`, or a borg-link Skill call)
whose final message holds a fenced block, the painted page. A borg-link call followed by a message with no fence is
judged like any other. /borg-link-up exempts nothing, as a prompt or a Skill call: its checkpoint's open items are
decisions, and Noah's rule is to ask every one through AskUserQuestion.

THE TURN is everything after the last real user prompt: not a harness-injected entry (`origin.kind` other than
`human`, a `<task-notification>`), not our own block fed back, and an image-only prompt counts. Claude Code's
transcript is JSONL of `{"type": "user" | "assistant", "message": {"content": str | [blocks]}}`;
Cortex's `transcript_path` is `<id>.json`, a metadata document with no messages, so its messages are
read from `<id>.history.jsonl` beside it (`{"role", "content": [blocks]}`, a prompt flagged `is_user_prompt`, tool calls
as `{"type": "tool_use", "tool_use": {"name": ...}}`).

NEVER BLOCKS TWICE: a payload with `stop_hook_active` true is the model's answer to our own block, so it passes. Cortex
may never send that flag, so a marker file per session (`<state root>/decision-gate/<session id>`) records the turn
blocked last, and the same turn passes. No local transcript holds a Stop-hook block, so its on-disk shape is unknown.
FAILS OPEN: no transcript, a transcript that cannot be read, a crash, all print nothing and exit 0. A plugin hook fires
in every session on the machine, so the scope is every session, Queen and repository alike.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import time
from pathlib import Path
from typing import Any

from borg_core import paths
from borg_core.checkpoint import precompact
from borg_core.decisiongate import core

TAIL_BYTES = 2 * 1024 * 1024
MARKER_MAX_AGE = 7 * 86400
_FEEDBACK_OPEN = re.compile(r"\A[\s>*+-]*(?:\[[^\]\n]*\]:\s*[>*+-]*\s*)?Stop hook feedback")
# The command is the prompt's opening: `/borg-link ...`, or the harness tags with `<command-name>` on the second line.
# `/borg-link-up` is not a board paint: its open items must be asked.
_BOARD_PAINT = re.compile(
    r"\A\s*(?:<command-message>[^<\n]*</command-message>\s*)?(?:<command-name>)?\s*/(?:borg-collective:)?borg-link"
    r"(?![-\w])"
)
_BOARD_SKILL = re.compile(r"^(?:borg-collective:)?borg-link(?:\s|$)")


def _split(text: str) -> list[str]:
    return text.splitlines()


def _tail_lines(path: str) -> tuple[list[str], bool]:
    """The last `TAIL_BYTES` of a file as lines, the first (possibly cut) line dropped, and whether it was cut."""
    with open(path, "rb") as handle:
        size = handle.seek(0, os.SEEK_END)
        handle.seek(max(0, size - TAIL_BYTES))
        raw = handle.read().decode("utf-8", errors="replace")
    lines = _split(raw)
    return (lines[1:], True) if size > TAIL_BYTES else (lines, False)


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
    """True when the turn is a /borg-link paint: the prompt is the command or the turn invoked the skill. The page's
    plain line restates its Waits on you list, which the skill asks, so the page itself is no request. It exempts the
    turn only with a fenced block in the final message (`_exempt`). /borg-link-up exempts nothing: a checkpoint's open
    items are decisions only Noah can make, and they must be asked."""
    return bool(_BOARD_PAINT.search(prompt)) or any(_BOARD_SKILL.search(name) for name in skills)


def _exempt(asked: bool, board: bool, message: str) -> bool:
    """True when the turn needs no gate: it called AskUserQuestion, or it is a board paint whose final message holds
    the painted page (a fenced block). A borg-link call followed by a fence-less message is judged normally."""
    return asked or (board and core.has_fence(message))


def _event(entry: dict[str, Any]) -> tuple[str, str, set[str]] | None:
    """`(kind, text, tool names)` of one transcript entry, kind `prompt` | `result` | `injected` | `assistant`;
    None to skip."""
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
        text = precompact.user_prompt_text(entry, commands=True, strict=True)
    else:
        text = precompact.user_prompt_text_cortex(entry, commands=True)
    feedback = bool(text) and _is_feedback(text)
    if feedback or (not text and "message" in entry and precompact.is_injected(entry) and not entry.get("isSidechain")):
        return "injected", "", set()  # not a prompt (our block fed back, a notification) but it ends the text run
    if not text and "message" in entry and _is_image_prompt(entry, blocks):
        return "prompt", "", set()
    return ("prompt", text, set()) if text else None


def _is_feedback(text: str) -> bool:
    """True when `text` is the gate's own block fed back: it opens with the harness label (after whitespace or a list
    dash) and holds the reason, whatever tag the harness wraps it in (`[<command path>]: `, a dash). A typed prompt that
    merely starts with the label, with no reason in it, is a prompt."""
    return _FEEDBACK_OPEN.match(text) is not None and core.reason() in text


def _is_image_prompt(entry: dict[str, Any], blocks: list[dict[str, Any]]) -> bool:
    """True for a typed prompt that is an image with no text: it starts a turn though it has no text to read."""
    if entry.get("isSidechain") or entry.get("isCompactSummary") or precompact.is_injected(entry):
        return False
    return any(b.get("type") == "image" for b in blocks)


def _scan(lines: list[str], truncated: bool = False) -> tuple[str, bool, bool, str]:
    """`(final assistant message, asked, board paint, key of the turn's prompt)`; see `read_turn` and `_turn_key`.

    `truncated` says `lines` is only the tail of the transcript. With no prompt in it the turn's start, an earlier ask
    and the borg-link exemption may all be out of the window, so the turn needs no gate (`asked` is True)."""
    events: list[tuple[str, str, set[str]]] = []
    keys: list[str] = []
    for raw in lines:
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        event = _event(entry) if isinstance(entry, dict) else None
        if event:
            events.append(event)
            keys.append(_turn_key(entry, event[1]))
    last_prompt = max((i for i, event in enumerate(events) if event[0] == "prompt"), default=-1)
    if truncated and last_prompt < 0:
        return "", True, False, ""
    turn = events[last_prompt + 1 :]
    prompt = events[last_prompt][1] if last_prompt >= 0 else ""
    skills = {name[len("skill:") :] for event in turn for name in event[2] if name.startswith("skill:")}
    asked = any(event[2] & core.ASK_TOOL_NAMES for event in turn)
    key = keys[last_prompt] if last_prompt >= 0 else ""
    return _final_text(turn), asked, _is_board_paint(prompt, skills), key


def _final_text(turn: list[tuple[str, str, set[str]]]) -> str:
    """The last run of assistant text in `turn`. Injected entries after it (a notification) do not cut it, so it is
    still the final message; one before it does."""
    end = len(turn)
    while end and turn[end - 1][0] == "injected":
        end -= 1
    tail: list[str] = []
    for kind, text, _ in reversed(turn[:end]):
        if kind != "assistant":
            break
        tail.append(text)
    return "\n".join(reversed([t for t in tail if t]))


def _turn_key(entry: dict[str, Any], text: str) -> str:
    """A stable name for the prompt that opens a turn: its uuid (Cortex: `id`, else a timestamp) plus a hash of its
    text."""
    stamp = entry.get("uuid") or entry.get("id") or entry.get("timestamp") or entry.get("user_sent_time") or ""
    return f"{stamp}:{hashlib.sha1(text.encode('utf-8', errors='replace')).hexdigest()[:12]}"


def read_turn(lines: list[str]) -> tuple[str, bool]:
    """`(final assistant message, whether the turn needs no gate)` from transcript lines of either format.

    The second item is True when the turn called AskUserQuestion or is a /borg-link board paint whose final message
    holds the painted page (a fenced block); the page's plain line restates its Waits on you list by design."""
    message, asked, board, _ = _scan(lines)
    return message, _exempt(asked, board, message)


def _marker(payload: dict[str, Any], transcript: str) -> Path:
    """The per-session file holding the key of the turn this gate last blocked, under borg's state root."""
    session = payload.get("session_id")
    name = session if isinstance(session, str) and session else os.path.basename(transcript)
    return paths.state_root() / "decision-gate" / re.sub(r"[^\w.-]", "_", name)


def _transcript_lines(path: str) -> tuple[list[str], bool]:
    if path.endswith(".json"):
        path = path[: -len(".json")] + ".history.jsonl"
    return _tail_lines(path)


def verdict(payload: dict[str, Any]) -> dict[str, str] | None:
    """The block decision for one Stop payload, or None to let the turn end."""
    transcript = payload.get("transcript_path")
    if payload.get("stop_hook_active") or not isinstance(transcript, str) or not transcript:
        return None
    given = payload.get("last_assistant_message")
    given = given if isinstance(given, str) and given.strip() else ""
    if given and not core.asks_for_decision(given):
        return None  # the cheap text test finds nothing to gate: skip reading the transcript
    try:
        message, asked, board, key = _scan(*_transcript_lines(transcript))
    except OSError:
        return None
    message = given or message
    if _exempt(asked, board, message) or not message or not core.asks_for_decision(message):
        return None
    return {"decision": "block", "reason": core.reason()} if _first_block(_marker(payload, transcript), key) else None


def _first_block(marker: Path, key: str) -> bool:
    """True, and record the turn, unless `marker` says this turn was already blocked once (Cortex may not send
    stop_hook_active)."""
    try:
        if marker.read_text(encoding="utf-8") == key:
            return False
    except OSError:
        pass
    try:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text(key, encoding="utf-8")
        _prune_markers(marker.parent)
    except OSError:
        pass
    return True


def _prune_markers(root: Path) -> None:
    """Delete markers under `root` untouched for `MARKER_MAX_AGE`: one small file per ever-blocked session otherwise."""
    cutoff = time.time() - MARKER_MAX_AGE
    for entry in root.iterdir():
        try:
            if entry.is_file() and entry.stat().st_mtime < cutoff:
                entry.unlink()
        except OSError:
            continue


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
