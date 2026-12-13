"""The impure half of the decision gate: `hooks/borg-decision-gate.sh` runs `python3 -m` on this as a Stop hook.

Reads the Stop payload on stdin, reads the turn out of the transcript, and prints `{"decision": "block", "reason": ...}`
when the turn's final assistant message asks Noah to decide (`core.asks_for_decision`) and no AskUserQuestion call
covered it. Otherwise it prints nothing.

EXEMPT: a `Chores:` line (inline, up to a second label on the same line) or the list items directly under a bare
`Chores:` line (to the first blank or non-list line), unless a chore asks (ends in an unanswered `?`),
and a fenced block (`core` blanks it), so a /borg-link paint's page, with its own Waits on you block, passes. Prose
outside the fence is judged like any other turn's: a Needs you list (a chore under it with no choice cue passes), a
Decide label, a question list or a "decide whether" sentence beside the page still blocks, and so does a paint with no
fence (the Queen skeleton). A turn that called AskUserQuestion is exempt unless its final message still has a decision
the asks did not cover. The Decisions rule is "ask every decision", so one ask does not excuse a plain-text
list of the rest: the decision lines of the final message (labels, "decide whether" sentences, question lists; a ref
in a report such as "Merged #10" does not count) are judged against everything the turn
asked (question, header, option labels and descriptions; `core.uncovered`, the eval grader's own test): a ref no ask
named, or a line with no ref that says nothing the ask did not, is unasked. An ask whose text cannot be read (Cortex
records an empty input) exempts the turn. /borg-link-up exempts nothing, as a prompt or a Skill call:
its checkpoint's open items are decisions, and Noah's rule is to ask every one through AskUserQuestion.

THE TURN is everything after the last prompt: a real user prompt (not a harness-injected entry, not our own block fed
back; an image-only prompt counts), or an injected entry (`origin.kind` other than `human`, a `<task-notification>`, a
peer or coordinator message) that arrives after the assistant ended a run and is answered by it. An injected entry
opens a turn with a key of its own, so a block in one turn never silences the next and an old ask never exempts it.
One that arrives mid-turn (after a tool result) or with no assistant message after it opens nothing. Claude Code's
transcript is JSONL of `{"type": "user" | "assistant", "message": {"content": str | [blocks]}}`; Cortex's
`transcript_path` is `<id>.json`, a metadata document with no messages, so its messages are read from
`<id>.history.jsonl` beside it (`{"role", "content": [blocks]}`, a prompt flagged `is_user_prompt`, tool calls as
`{"type": "tool_use", "tool_use": {"name": ...}}`).

NEVER BLOCKS TWICE per turn, whoever sent the stop: a marker file per session
(`<state root>/decision-gate/<session id>`) records the key of the turn blocked last, and the same turn passes.
`stop_hook_active` is NOT trusted alone: it is also true when a different Stop hook blocked, and a list ungated on that
continuation is a miss. Our own block fed back is
recognized by its reason text, whatever prefix the host wraps it in, and is not a prompt. When the host says
`stop_hook_active` and the marker cannot be written, the gate passes: it could not record its block, so it must not make
one that could repeat. No local transcript holds a Stop-hook block, so its on-disk shape is unknown.
THE CARD CHECK (`BORG_CARD_GATE`: `dry` default | `block` | `0`) judges each checkpoint under `.borg/checkpoints/` that
a Write, Edit or MultiEdit call in the turn touched: a `Waits on you` item with no decision card that `core.card_gaps`
calls a decision is flagged. Dry appends a row per item to `card-gate.jsonl` in the state root (`retention.rotate_log`)
and never blocks; block blocks through the same per-turn marker, so the two checks block a turn once between them.
`BORG_DECISION_GATE=0` turns off both. Directive: the 2026-12-07 link-up-enforces-decision-cards directive.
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
from typing import Any, NamedTuple

from borg_core import paths, retention
from borg_core.checkpoint import precompact
from borg_core.decisiongate import core

TAIL_BYTES = 2 * 1024 * 1024
# A turn's opening prompt can be far back on a long autonomous turn: the backward read grows 4x per chunk to this bound.
MAX_BYTES = 64 * 1024 * 1024
MARKER_MAX_AGE = 7 * 86400
WRITE_TOOL_NAMES = frozenset({"Write", "Edit", "MultiEdit"})
CHECKPOINT_DIR = "/.borg/checkpoints/"
LEDGER = "card-gate.jsonl"


class _Event(NamedTuple):
    """One transcript entry. `kind` is `prompt` | `result` | `injected` | `feedback` | `assistant`; `names` are the tool
    names it calls; `asked` is the text of the questions its AskUserQuestion calls
    put."""

    kind: str
    text: str
    names: frozenset[str]
    asked: str
    key: str = ""
    written: tuple[str, ...] = ()


class _Turn(NamedTuple):
    """What the gate reads of the current turn; see `_scan`."""

    message: str
    asked: bool
    ask_text: str
    key: str
    lost: bool = False
    written: tuple[str, ...] = ()


def _split(text: str) -> list[str]:
    return text.splitlines()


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


def _tool_input(block: dict[str, Any]) -> dict[str, Any]:
    """The input of a tool call: Claude Code puts it on the block, Cortex inside `tool_use`."""
    inner = block.get("tool_use")
    args = (inner.get("input") if isinstance(inner, dict) else None) or block.get("input")
    return args if isinstance(args, dict) else {}


def _ask_text(block: dict[str, Any]) -> str:
    """Everything an AskUserQuestion call put (`core.ask_text`); '' for any other block or an input that is not
    readable (Cortex records an empty one)."""
    if _tool_name(block) not in core.ASK_TOOL_NAMES:
        return ""
    questions = _tool_input(block).get("questions")
    return core.ask_text(questions) if isinstance(questions, list) else ""


def _written_path(block: dict[str, Any]) -> str:
    """The checkpoint file a Write or Edit call touched, else ''."""
    if _tool_name(block) not in WRITE_TOOL_NAMES:
        return ""
    path = _tool_input(block).get("file_path")
    return path if isinstance(path, str) and CHECKPOINT_DIR in path and path.endswith(".md") else ""


def _exempt(turn: _Turn, message: str) -> bool:
    """True when the turn needs no gate: the final message holds no decision (a fenced page's own Waits on you block is
    none), or the turn called AskUserQuestion and every decision line of the message was covered by the asks (an ask
    whose text is unreadable covers the message: fail open)."""
    if not message or not core.asks_for_decision(message):
        return True
    return turn.asked and (not turn.ask_text.strip() or not core.uncovered(message, turn.ask_text))


def _event(entry: dict[str, Any]) -> _Event | None:
    """The `_Event` of one transcript entry; None to skip."""
    nested = entry.get("message")
    message: dict[str, Any] = nested if isinstance(nested, dict) else entry
    role = message.get("role") or entry.get("type")
    blocks = _blocks(message.get("content"))
    if role == "assistant":
        text = "\n".join(b["text"] for b in blocks if b.get("type") == "text" and isinstance(b.get("text"), str))
        names = {n for n in map(_tool_name, blocks) if n}
        asked = " ".join(filter(None, map(_ask_text, blocks)))
        return _Event(
            "assistant", text, frozenset(names), asked, written=tuple(filter(None, map(_written_path, blocks)))
        )
    if role != "user" or (entry.get("isMeta") and not _is_peer(entry)):
        return None
    if any(b.get("type") == "tool_result" for b in blocks):
        return _Event("result", "", frozenset(), "")
    return _user_event(entry, blocks)


def _is_peer(entry: dict[str, Any]) -> bool:
    """True for a peer message (another session or subagent hand-back). The harness writes it as a meta entry with
    `origin.kind` `peer`, unlike hook output and system reminders, which are meta too and open nothing."""
    origin = entry.get("origin")
    return isinstance(origin, dict) and origin.get("kind") == "peer"


def _user_event(entry: dict[str, Any], blocks: list[dict[str, Any]]) -> _Event | None:
    """The `_Event` of a user entry that is no tool result: our own block fed back, a prompt, or an injected entry."""
    claude = "message" in entry
    if claude and _is_feedback(precompact.user_prompt_text(entry, commands=True), precompact.is_injected(entry)):
        return _Event("feedback", "", frozenset(), "")
    if claude:
        text = precompact.user_prompt_text(entry, commands=True, strict=True)
    else:
        text = precompact.user_prompt_text_cortex(entry, commands=True)
        if _is_feedback(text):
            return _Event("feedback", "", frozenset(), "")
    kind = "prompt" if text else _empty_user_kind(entry, blocks)
    key = _turn_key(entry, text or json.dumps(entry.get("message", entry)))
    return _Event(kind, text, frozenset(), "", key) if kind else None


def _empty_user_kind(entry: dict[str, Any], blocks: list[dict[str, Any]]) -> str:
    """The kind of a Claude Code user entry with no prompt text: `injected` (a notification, a peer message; it opens
    no prompt but ends a text run), `prompt` for an image-only prompt, else '' (skip)."""
    if "message" not in entry:
        return ""
    if precompact.is_injected(entry) and not entry.get("isSidechain"):
        return "injected"
    return "prompt" if _is_image_prompt(entry, blocks) else ""


def _is_feedback(text: str, injected: bool = False) -> bool:
    """True when `text` is the gate's own block fed back: it holds the reason, after whatever the harness puts in front
    of it (`Stop hook feedback:`, a `[<command path>]: ` tag, a dash). Recognition rests on the reason text alone, since
    no transcript on disk shows the wrapper and Cortex may word it differently. A typed prompt that is only the reason,
    or merely starts like the label, is a prompt, unless the harness marked the entry as injected."""
    if text and core.CARD_LEAD in text:
        return injected or not text.strip().startswith(core.CARD_LEAD)
    return bool(text) and core.reason() in text and (injected or text.strip() != core.reason())


def _is_image_prompt(entry: dict[str, Any], blocks: list[dict[str, Any]]) -> bool:
    """True for a typed prompt that is an image with no text: it starts a turn though it has no text to read."""
    if entry.get("isSidechain") or entry.get("isCompactSummary") or precompact.is_injected(entry):
        return False
    return any(b.get("type") == "image" for b in blocks)


def _opens(events: list[_Event], index: int) -> bool:
    """True when the event at `index` opens a turn: a prompt, or an injected entry that `_opens_turn`."""
    return events[index].kind == "prompt" or (events[index].kind == "injected" and _opens_turn(events, index))


def _opens_turn(events: list[_Event], index: int) -> bool:
    """True when the injected entry at `index` starts a turn: the assistant had ended a run just before it (not a tool
    result, which is mid-turn) and answers it after. A trailing one, answered by nothing, opens nothing."""
    return (
        index > 0
        and events[index - 1].kind == "assistant"
        and any(event.kind == "assistant" for event in events[index + 1 :])
    )


def _parse(lines: list[str]) -> list[_Event]:
    """The `_Event`s of transcript lines of either format."""
    events: list[_Event] = []
    for raw in lines:
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        event = _event(entry) if isinstance(entry, dict) else None
        if event:
            events.append(event)
    return events


def _scan(lines: list[str], truncated: bool = False) -> _Turn:
    """The current `_Turn` from transcript lines: see `_turn_of`."""
    return _turn_of(_parse(lines), truncated)


def _turn_of(events: list[_Event], truncated: bool = False) -> _Turn:
    """The current `_Turn` of `events`: the final assistant message, whether the turn asked, the text of its questions,
    and the key of the entry that opened it.

    `truncated` says `events` is only the tail of the transcript. With no turn start in it the turn's start is out of
    the window: the turn comes back `lost` for the caller to judge as it is. The asks inside the window still count, as
    the turn's own; an ask before it does not."""
    start = max((i for i in range(len(events)) if _opens(events, i)), default=-1)
    turn = events[start + 1 :]
    asked = any(event.names & core.ASK_TOOL_NAMES for event in turn)
    ask_text = " ".join(event.asked for event in turn if event.asked)
    key = events[start].key if start >= 0 else ""
    written = tuple(dict.fromkeys(path for event in turn for path in event.written))
    return _Turn(_final_text(turn), asked, ask_text, key, truncated and start < 0, written)


def _final_text(turn: list[_Event]) -> str:
    """The last run of assistant text in `turn`. Injected and feedback entries after it do not cut it, so it is still
    the final message; one before it does."""
    end = len(turn)
    while end and turn[end - 1].kind in ("injected", "feedback"):
        end -= 1
    tail: list[str] = []
    for event in reversed(turn[:end]):
        if event.kind != "assistant":
            break
        tail.append(event.text)
    return "\n".join(reversed([t for t in tail if t]))


def _turn_key(entry: dict[str, Any], text: str) -> str:
    """A stable name for the entry that opens a turn: its uuid (Cortex: `id`, else a timestamp) plus a hash of its
    text."""
    stamp = entry.get("uuid") or entry.get("id") or entry.get("timestamp") or entry.get("user_sent_time") or ""
    return f"{stamp}:{hashlib.sha1(text.encode('utf-8', errors='replace')).hexdigest()[:12]}"


def _marker(payload: dict[str, Any], transcript: str) -> Path:
    """The per-session file holding the key of the turn this gate last blocked, under borg's state root."""
    session = payload.get("session_id")
    name = session if isinstance(session, str) and session else os.path.basename(transcript)
    return paths.state_root() / "decision-gate" / re.sub(r"[^\w.-]", "_", name)


def _read_turn(path: str) -> _Turn:
    """The current turn of the transcript at `path`. Reads backwards once, a chunk at a time (the first is
    `TAIL_BYTES`, then 4x the last, up to `MAX_BYTES` in all), parsing each line once, and stops at the first chunk
    that holds the turn's opening entry. One not found comes back `lost`."""
    if path.endswith(".json"):
        path = path[: -len(".json")] + ".history.jsonl"
    events: list[_Event] = []
    carry = b""
    with open(path, "rb") as handle:
        end = handle.seek(0, os.SEEK_END)
        floor = max(0, end - MAX_BYTES)
        pos, size = end, TAIL_BYTES
        while True:
            low = max(floor, pos - size)
            handle.seek(low)
            parts = (handle.read(pos - low) + carry).split(b"\n")
            carry = parts[0] if low > 0 else b""
            lines = parts[1:] if low > 0 else parts
            events = _parse([line.decode("utf-8", errors="replace") for line in lines]) + events
            if low == floor or any(_opens(events, i) for i in range(len(events))):
                return _turn_of(events, low > 0)
            pos, size = low, size * 4


def card_mode() -> str:
    """`BORG_CARD_GATE`: `0` (off), `block`, or `dry` (the default, and any other value)."""
    value = os.environ.get("BORG_CARD_GATE", "")
    return value if value in ("0", "block") else "dry"


def _flagged(turn: _Turn, cwd: str) -> list[tuple[str, str]]:
    """`(checkpoint path, title)` for each one-line decision in a checkpoint this turn wrote. A file that cannot be read
    or judged is skipped: the check fails open."""
    flagged: list[tuple[str, str]] = []
    for path in turn.written:
        try:
            text = Path(os.path.join(cwd, path)).read_text(encoding="utf-8", errors="replace")
            flagged.extend((path, title) for title in core.card_gaps(text))
        # JUSTIFICATION: one bad checkpoint must not stop the gate; the fail-open contract is the point.
        except Exception:  # pylint: disable=broad-exception-caught
            continue
    return flagged


def _repository(checkpoint: str) -> str:
    """The name of the repository a `<root>/.borg/checkpoints/<file>` belongs to: its root's directory name."""
    return checkpoint.split(CHECKPOINT_DIR)[0].rstrip("/").rsplit("/", 1)[-1]


def _log_flagged(flagged: list[tuple[str, str]]) -> None:
    """Append one JSONL row per flagged item to `card-gate.jsonl` in the state root. Never raises."""
    if not flagged:
        return
    ledger = paths.state_root() / LEDGER
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    rows = "".join(
        json.dumps({"ts": stamp, "repository": _repository(path), "checkpoint": path, "title": title}) + "\n"
        for path, title in flagged
    )
    try:
        ledger.parent.mkdir(parents=True, exist_ok=True)
        retention.rotate_log(ledger)
        with ledger.open("a", encoding="utf-8") as handle:
            handle.write(rows)
    except OSError:
        pass


def verdict(payload: dict[str, Any]) -> dict[str, str] | None:
    """The block decision for one Stop payload, or None to let the turn end. Two checks share one once-per-turn marker:
    the final message (`core.asks_for_decision`) and, in `BORG_CARD_GATE=block`, the checkpoints the turn wrote."""
    transcript = payload.get("transcript_path")
    if not isinstance(transcript, str) or not transcript:
        return None
    given = payload.get("last_assistant_message")
    given = given if isinstance(given, str) and given.strip() else ""
    mode = card_mode()
    if mode == "0" and given and not core.asks_for_decision(given):
        return None  # card check off and the cheap text test finds nothing to gate: skip reading the transcript
    try:
        turn = _read_turn(transcript)
    except OSError:
        return None
    message = given or turn.message
    flagged = [] if mode == "0" or turn.lost else _flagged(turn, str(payload.get("cwd") or ""))
    if mode == "dry":
        _log_flagged(flagged)
    reasons = []
    if not _exempt(turn, message):
        reasons.append(core.reason())
    if mode == "block" and flagged:
        reasons.append(core.card_reason(list(dict.fromkeys(title for _, title in flagged))))
    if not reasons:
        return None
    key = _turn_key({}, "lost:" + message) if turn.lost else turn.key
    if not _first_block(_marker(payload, transcript), key, bool(payload.get("stop_hook_active"))):
        return None
    return {"decision": "block", "reason": " ".join(reasons)}


def _first_block(marker: Path, key: str, active: bool = False) -> bool:
    """True, and record the turn, unless `marker` says this turn was already blocked once. With `active` (the host says
    a Stop hook already blocked this stop) an unrecorded block is refused: a block that cannot be remembered could
    repeat."""
    try:
        if marker.read_text(encoding="utf-8") == key:
            return False
    except OSError:
        pass
    try:
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text(key, encoding="utf-8")
    except OSError:
        return not active
    try:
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
