"""Transcript entries (parsed JSONL dicts) to the few facts the report needs. Pure: no file or network access."""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from datetime import datetime, timezone

from borg_core.spend.command import makes_pr, mentions_pr_create

SYNTHETIC = "<synthetic>"
PR_URL = re.compile(r"https://github\.com/([\w.-]+/[\w.-]+)/pull/(\d+)")
_WORKTREE = re.compile(r"/[^ ;\"]*/borg/worktrees/[^ ;\"]*")
_WAIT_CI = re.compile(r"gh pr checks|until |sleep ")
_TEST = re.compile(r"make |pytest|bats|ruff|shellcheck|npm |uv run")
_GH = re.compile(r"gh |curl ")
_GIT = re.compile(
    r"git [-a-zA-Z/ ]*(worktree|fetch|pull|push|rebase|checkout|merge|commit|add|status|log|diff|rev-parse|branch"
    r"|stash|reset|cherry-pick|show)"
)
_READ = re.compile(r"^(grep|rg|find|sed -n|cat|head|tail|ls|wc|jq) |\| *(grep|head|tail|jq)")
# A create that finds an open PR prints `... already exists:` and the URL of the PR opened earlier, on that line or the
# next. An unrelated line between the two is not that message.
_EXISTS = re.compile(r"already exists(?:[^\n]*?|[^\n]*\n[ \t]*)(" + PR_URL.pattern + ")")
# Tools that wait on a person, not on work: their duration is not a reason the cache went cold.
HUMAN_TOOLS = frozenset({"AskUserQuestion", "ExitPlanMode"})
CI_WAIT_KIND = "Bash:wait-ci"


def parse_ts(text: str) -> datetime:
    """An ISO-8601 timestamp (Z or offset) as an aware UTC datetime; a naive value is read as UTC."""
    value = datetime.fromisoformat(text.replace("Z", "+00:00"))
    # JUSTIFICATION: stdlib datetime method chain
    return value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)  # pylint: disable=clean-arch-demeter


def bash_kind(command: str) -> str:
    """Classify a Bash command the way the baseline jq did."""
    cmd = _WORKTREE.sub("WT", command)
    for pattern, kind in (
        (_WAIT_CI, CI_WAIT_KIND),
        (_TEST, "Bash:test"),
        (_GH, "Bash:gh"),
        (_GIT, "Bash:git"),
        (_READ, "Bash:read"),
    ):
        if pattern.search(cmd):
            return kind
    return "Bash:other"


@dataclass(frozen=True)
class ToolUse:
    """One tool_use block: its id, the classified kind, whether it creates a PR, and whether it might have.

    `maybe` is the recall fallback: the tokenizer saw no PR-creating invocation, but the raw command has `gh` and
    `pr create` or `pr new` as words, so a URL that stands alone on a line of the result still counts.
    """

    id: str
    kind: str
    pr: bool = False
    maybe: bool = False


@dataclass
# JUSTIFICATION: a flat record of one transcript entry; grouping the token counts would just rename them
class Assist:  # pylint: disable=too-many-instance-attributes
    """One assistant entry carrying usage (several entries can share a message id)."""

    msg_id: str
    model: str
    ts: datetime
    fresh: int
    out: int
    write_total: int
    write_5m: int | None
    write_1h: int
    read: int
    tools: tuple[ToolUse, ...] = ()


@dataclass
class Transcript:
    """Everything the report reads from one transcript file."""

    key: str
    agent: bool = False
    agent_type: str = ""
    assists: list[Assist] = field(default_factory=list)
    results: dict[str, tuple[datetime, str]] = field(default_factory=dict)
    boundaries: list[datetime] = field(default_factory=list)
    pr_links: list[tuple[datetime, str]] = field(default_factory=list)


class TranscriptError(ValueError):
    """A transcript entry that cannot be read: the CLI reports it by name and exits 2."""


def _ts(entry: dict, key: str) -> datetime | None:
    """The entry's timestamp, None when absent; a present but unreadable one is a malformed entry."""
    raw = entry.get("timestamp")
    if not raw:
        return None
    if not isinstance(raw, str):
        raise TranscriptError(f"{key}: a timestamp is not a string: {raw!r}")
    try:
        return parse_ts(raw)
    except ValueError as exc:
        raise TranscriptError(f"{key}: a timestamp is not ISO-8601: {raw!r}") from exc


def _count(usage: dict, name: str, key: str) -> int:
    value = usage.get(name) or 0
    if isinstance(value, bool) or not isinstance(value, int):
        raise TranscriptError(f"{key}: usage.{name} is not a count: {value!r}")
    return value


def _tool(block: dict) -> ToolUse:
    name = block.get("name") or "?"
    raw_id = block.get("id")
    ident = raw_id if isinstance(raw_id, str) else ""
    if name != "Bash":
        return ToolUse(ident, name)
    args = block.get("input")
    command = args.get("command") if isinstance(args, dict) else ""
    command = command if isinstance(command, str) else ""
    creates = makes_pr(command)
    return ToolUse(ident, bash_kind(command), creates, not creates and mentions_pr_create(command))


def _assist(entry: dict, key: str) -> Assist | None:
    msg = entry.get("message")
    msg = msg if isinstance(msg, dict) else {}
    usage = msg.get("usage")
    model = msg.get("model") or ""
    ts = _ts(entry, key)
    if usage is None or model == SYNTHETIC or ts is None:
        return None
    if not isinstance(usage, dict):
        raise TranscriptError(f"{key}: usage is not an object: {usage!r}")
    split = usage.get("cache_creation") or {}
    if not isinstance(split, dict):
        raise TranscriptError(f"{key}: usage.cache_creation is not an object: {split!r}")
    content = msg.get("content")
    blocks = [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []
    write_5m = split.get("ephemeral_5m_input_tokens")
    return Assist(
        msg_id=str(msg.get("id") or entry.get("uuid") or ""),
        model=str(model),
        ts=ts,
        fresh=_count(usage, "input_tokens", key),
        out=_count(usage, "output_tokens", key),
        write_total=_count(usage, "cache_creation_input_tokens", key),
        write_5m=None if write_5m is None else _count(split, "ephemeral_5m_input_tokens", key),
        write_1h=_count(split, "ephemeral_1h_input_tokens", key),
        read=_count(usage, "cache_read_input_tokens", key),
        tools=tuple(_tool(b) for b in blocks if b.get("type") == "tool_use"),
    )


def _result_text(block: dict) -> str:
    content = block.get("content")
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(str(p.get("text") or "") for p in content if isinstance(p, dict))
    return ""


def _pr_text(block: dict) -> str:
    """The result text PR URLs are read from.

    A create that found an open PR prints its URL after `already exists`, and a chain that carries on past the failure
    (`|| gh pr view`, `; echo done`) still exits 0 and may print it again. So whatever `is_error` says, that PR is old:
    every copy of its URL is dropped. A URL the same result opened stays.
    """
    text = _result_text(block)
    for old in {match.group(1) for match in _EXISTS.finditer(text)}:
        text = re.sub(re.escape(old) + r"(?!\d)", "", text)
    return text if "/pull/" in text else ""


def _results(entry: dict, out: dict[str, tuple[datetime, str]], key: str) -> None:
    message = entry.get("message")
    content = message.get("content") if isinstance(message, dict) else None
    ts = _ts(entry, key)
    if not isinstance(content, list) or ts is None:
        return
    for block in content:
        if isinstance(block, dict) and block.get("type") == "tool_result" and isinstance(block.get("tool_use_id"), str):
            out[block["tool_use_id"]] = (ts, _pr_text(block))


def _on_assistant(entry: dict, out: Transcript) -> None:
    assist = _assist(entry, out.key)
    if assist:
        out.assists.append(assist)


def _on_user(entry: dict, out: Transcript) -> None:
    ts = _ts(entry, out.key)
    if entry.get("isCompactSummary") and ts:
        out.boundaries.append(ts)
    _results(entry, out.results, out.key)


def _on_pr_link(entry: dict, out: Transcript) -> None:
    ts, url = _ts(entry, out.key), entry.get("prUrl")
    if ts and isinstance(url, str) and PR_URL.match(url):
        out.pr_links.append((ts, url))


def _on_system(entry: dict, out: Transcript) -> None:
    ts = _ts(entry, out.key)
    if entry.get("subtype") == "compact_boundary" and ts:
        out.boundaries.append(ts)


_HANDLERS = {"assistant": _on_assistant, "user": _on_user, "pr-link": _on_pr_link, "system": _on_system}


def parse_transcript(entries, key: str, agent: bool = False, agent_type: str = "") -> Transcript:
    """Reduce an iterable of parsed JSONL values to a Transcript; lines the report does not read are dropped.

    A line that is not an object is skipped. A timestamp or usage of the wrong shape raises TranscriptError.
    """
    out = Transcript(key=key, agent=agent, agent_type=agent_type)
    for entry in entries:
        kind = entry.get("type") if isinstance(entry, dict) else None
        handler = _HANDLERS.get(kind) if isinstance(kind, str) else None
        if handler:
            handler(entry, out)
    return out
