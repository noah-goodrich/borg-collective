"""Transcript line extractor: one Claude Code JSONL line in, zero or more searchable rows out.

WHITELIST (what is indexed): the text of user and assistant messages, and each ``tool_use`` block as one row whose body
is the tool name plus the string values of its input. Everything else is skipped: ``thinking`` blocks, ``tool_result``
blocks, attachments, snapshots, titles and any record flagged ``isMeta``. Bump EXTRACTOR_VERSION when this changes: the
catalog is stale until rebuilt.

A row is (part, ts, role, uuid, body): ``part`` is the index of the content block in the message (0 for a plain string),
so ``(uuid, part)`` identifies a row across files that copy the same line (a resumed session).
"""

from __future__ import annotations

import json
from typing import Any, NamedTuple

EXTRACTOR_VERSION = 1
_TOOL_INPUT_CAP = 4000


class Row(NamedTuple):
    """One extracted record, before it gets a file id and a line number."""

    part: int
    ts: str | None
    role: str
    uuid: str | None
    body: str


def _tool_body(block: dict[str, Any]) -> str:
    tool_input = block.get("input")
    values = tool_input.values() if isinstance(tool_input, dict) else []
    strings = [v for v in values if isinstance(v, str) and v.strip()]
    return f"{block.get('name', '')} {' '.join(strings)}".strip()[:_TOOL_INPUT_CAP]


def extract_line(raw: bytes) -> list[Row]:
    """Rows for one JSONL line; a line that is not JSON, or is not a user/assistant message, yields none."""
    try:
        obj = json.loads(raw)
    except ValueError:
        return []
    if not isinstance(obj, dict) or obj.get("type") not in ("user", "assistant") or obj.get("isMeta"):
        return []
    message = obj.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    role = obj["type"]
    uuid = obj.get("uuid") if isinstance(obj.get("uuid"), str) else None
    ts = obj.get("timestamp") if isinstance(obj.get("timestamp"), str) else None
    if isinstance(content, str):
        return [Row(0, ts, role, uuid, content)] if content.strip() else []
    rows: list[Row] = []
    for part, block in enumerate(content if isinstance(content, list) else []):
        if not isinstance(block, dict):
            continue
        kind = block.get("type")
        if kind == "text" and isinstance(block.get("text"), str) and block["text"].strip():
            rows.append(Row(part, ts, role, uuid, block["text"]))
        elif kind == "tool_use":
            body = _tool_body(block)
            if body:
                rows.append(Row(part, ts, "tool_use", uuid, body))
    return rows
