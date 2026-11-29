"""Pure logic for the recon fan-out engine (ports lib/recon.sh).

This module is UNCONDITIONALLY free of raw I/O: no subprocess, no file open(), no network, no
environment reads. Every function here takes already-gathered data as arguments and returns plain
data structures or strings. All I/O (filesystem walks, subprocess calls, environment lookups) lives
in shell.py, which calls into this module for the actual logic.

Mirrors lib/recon.sh's Recon Contract v0:
  Item = {project, source, ref, title, state, changed, owner, action_needed, urgency, one_line}
  Track = {source, summary, items, ok, dropped, deduped}
(`deduped` counts this track's items dropped as cross-source duplicates of a ref another track
reported more recently — set by dedup_cross_source, surfaced in the sources summary and digest.)
"""

from __future__ import annotations

import json
import re
from typing import Any

from borg_core import timefmt

VALID_OWNERS = {"you", "agent", "unknown"}
VALID_URGENCIES = {"now", "this_week", "fyi"}
REQUIRED_ITEM_STRING_FIELDS = ("project", "source", "ref", "title", "state", "changed", "one_line")

_RESOLVED_STATE_RE = re.compile(r"resolv|close|merg|done|fixed|shipped|complete", re.IGNORECASE)

# Re-exported: mirrors _recon_epoch_to_iso. The same shape as borg_core.link.core.format_iso and a
# recon/cli.py inline; see borg_core/timefmt.py's module docstring for why the third copy was
# consolidated there instead of re-derived here.
epoch_to_iso = timefmt.epoch_to_iso


def resolve_since(
    explicit_since: str,
    checkpoint_epoch: int | None,
    marker_value: str | None,
    fallback_epoch: int,
) -> str:
    """Resolve the `since` marker. Precedence mirrors _recon_resolve_since:

    1. explicit ISO ts (if non-empty)
    2. newest .borg checkpoint mtime (already resolved to an epoch by the caller)
    3. the last-run marker value (already read + trimmed by the caller)
    4. fallback epoch (caller computes "24h ago" or similar)
    """
    if explicit_since:
        return explicit_since
    if checkpoint_epoch is not None:
        return epoch_to_iso(checkpoint_epoch)
    if marker_value:
        return marker_value
    return epoch_to_iso(fallback_epoch)


def dedup_adapters(candidates: list[tuple[str, str]]) -> list[tuple[str, str]]:
    """Dedup discovered adapter candidates by source name, first-on-path wins.

    Args:
        candidates: ordered list of (source, absolute_path) tuples, in search-path order
            (already filtered to executable files by the caller).

    Mirrors _recon_discover_adapters's dedup pass.
    """
    seen: set[str] = set()
    result: list[tuple[str, str]] = []
    for source, path in candidates:
        if source in seen:
            continue
        seen.add(source)
        result.append((source, path))
    return result


def validate_track(track: Any) -> bool:
    """Validate a track object: {"source": str, "summary": str, "items": list}."""
    if not isinstance(track, dict):
        return False
    return (
        isinstance(track.get("source"), str)
        and isinstance(track.get("summary"), str)
        and isinstance(track.get("items"), list)
    )


def validate_item(item: Any) -> bool:
    """Validate one Item against the v0 schema (required fields + enum constraints)."""
    if not isinstance(item, dict):
        return False
    for field in REQUIRED_ITEM_STRING_FIELDS:
        if not isinstance(item.get(field), str):
            return False
    if item.get("owner") not in VALID_OWNERS:
        return False
    if not isinstance(item.get("action_needed"), bool):
        return False
    if item.get("urgency") not in VALID_URGENCIES:
        return False
    return True


def build_failed_track(source: str, rc: int | str) -> dict:
    """Synthetic failed-track object, mirrors the failure path of _recon_run_adapter."""
    return {
        "source": source,
        "summary": f"track failed (rc={rc}) or emitted malformed output",
        "items": [],
        "ok": False,
    }


def build_postprocess_failed_track(source: str) -> dict:
    """Synthetic failed-track object for a post-processing (jq-equivalent) failure."""
    return {"source": source, "summary": "post-processing failed", "items": [], "ok": False}


def normalize_track(track: dict) -> dict:
    """Filter a validated track's items to schema-valid ones, counting drops.

    Mirrors the jq post-processing step in _recon_run_adapter: keep only schema-valid items,
    tag ok=true, and record how many items were dropped.
    """
    items = track.get("items", [])
    valid_items = [item for item in items if validate_item(item)]
    dropped = len(items) - len(valid_items)
    result = dict(track)
    result["ok"] = True
    result["dropped"] = dropped
    result["items"] = valid_items
    return result


def process_adapter_output(source: str, raw: str | None, rc: int) -> dict:
    """Turn one adapter's raw subprocess output into a normalized track object.

    Mirrors _recon_run_adapter's decision tree end to end, minus the actual subprocess call
    (the caller/shell.py supplies raw stdout + return code).
    """
    if rc != 0 or not raw:
        return build_failed_track(source, rc)
    try:
        parsed = json.loads(raw)
    except (ValueError, TypeError):
        return build_failed_track(source, rc)
    if not validate_track(parsed):
        return build_failed_track(source, rc)
    try:
        return normalize_track(parsed)
    except (TypeError, KeyError):
        return build_postprocess_failed_track(source)


def _changed_ts(item: dict) -> str:
    """The item's recency key: first ISO timestamp in the prose `changed` field, UTC-normalized.

    Offset-aware — `2026-08-21T17:30:00-07:00` IS newer than `2026-08-21T23:00:00Z`; an item with no
    parseable timestamp sorts oldest. Mechanics live in `timefmt.iso_in_prose_to_utc` (Domain modules
    are Demeter-strict; datetime handling is timefmt's charter).
    """
    return timefmt.iso_in_prose_to_utc(str(item.get("changed") or ""))


def dedup_cross_source(tracks: list[dict]) -> tuple[list[dict], list[dict]]:
    """Drop cross-source duplicates of the same ref before the repository merge.

    Two sources reporting the same ref are the same artifact reported twice — both flowing through
    inflates every downstream count (measured 2026-08-21: one PR rendered twice inside a single
    spine workstream the day a second adapter existed). Identity here is the IDENTICAL ref string
    only; linking a Jira `PROJ-123` to the `org/repo#45` it tracks is entity resolution and stays
    out of scope.

    The newest `changed` wins. `changed` is PROSE by contract (the github adapter emits
    "updated <ISO>; state=..."), so the comparison extracts the first ISO-8601 timestamp from the
    string — comparing the raw prose lexically would make the winner depend on each source's phrasing
    prefix, not on time. Extracted timestamps compare lexically (ISO sorts); an item with no
    timestamp in `changed` compares as oldest. Ties keep the first track's item, and track order is
    adapter discovery order, so the outcome is deterministic. Each track records how many of its
    items lost as `deduped`. When the winner and a loser disagree on `state` — or on which
    `project` owns the ref, which silently empties the loser's repository bucket — that is a real
    contradiction between sources, emitted for the human and never resolved silently, same policy
    as the checkpoint-vs-source detector.

    Returns `(tracks, contradictions)` with each track's `items` filtered and `deduped` set.
    """
    winners: dict[str, dict] = {}
    for track in tracks:
        for item in track.get("items", []):
            ref = item.get("ref")
            if not ref:
                continue
            best = winners.get(ref)
            if best is None or _changed_ts(item) > _changed_ts(best):
                winners[ref] = item

    contradictions: list[dict] = []
    deduped_tracks: list[dict] = []
    for track in tracks:
        kept: list[dict] = []
        lost = 0
        for item in track.get("items", []):
            ref = item.get("ref")
            winner = winners.get(ref) if ref else None
            if winner is None or winner is item:
                kept.append(item)
                continue
            lost += 1
            if item.get("state") != winner.get("state"):
                # The digest renders project/ref/note; the *_says keys carry the detail for the
                # the /borg-link recon reference, named for what they are (this is source-vs-source, not the
                # checkpoint-vs-source shape repository_contradictions emits).
                contradictions.append(
                    {
                        "project": winner.get("project"),
                        "ref": ref,
                        "kept_says": f"{winner.get('source')} reports state {winner.get('state')!r} (newer)",
                        "dropped_says": f"{item.get('source')} reports state {item.get('state')!r}",
                        "note": (
                            "two sources disagree on this item's state — the newer report "
                            "was kept, confirm which is right"
                        ),
                    }
                )
            if item.get("project") != winner.get("project"):
                # A repository divergence is worse than a state one: the loser's copy vanishes from its
                # repository's bucket entirely, so `--projects <loser's>` filters and per-repository digests
                # silently lose the item. Surfaced, never resolved — the sources disagree about which
                # repository owns this ref, and only a human knows.
                contradictions.append(
                    {
                        "project": winner.get("project"),
                        "ref": ref,
                        "kept_says": (
                            f"{winner.get('source')} files this under repository {winner.get('project')!r} (newer)"
                        ),
                        "dropped_says": f"{item.get('source')} files this under repository {item.get('project')!r}",
                        "note": (
                            "two sources file this item under different repositories — it now appears "
                            "only under the kept repository; confirm which is right"
                        ),
                    }
                )
        result = dict(track)
        result["items"] = kept
        result["deduped"] = lost
        deduped_tracks.append(result)
    return deduped_tracks, contradictions


def merge_by_repository(tracks: list[dict]) -> dict[str, list[dict]]:
    """Merge all track item arrays into a flat item list grouped by repository.

    Mirrors _recon_merge_by_project (jq group_by).
    """
    by_repository: dict[str, list[dict]] = {}
    for track in tracks:
        for item in track.get("items", []):
            repository = item.get("project")
            if not isinstance(repository, str):
                continue
            by_repository.setdefault(repository, []).append(item)
    return by_repository


def extract_checkpoint_blockers(checkpoint_text: str) -> str:
    """Extract the raw '## 4. Blockers' section text from a checkpoint's markdown body.

    Mirrors the awk one-liner in _recon_checkpoint_blockers: captures lines after a
    '## 4. Blockers' (or '## 4 Blockers') heading up to (not including) the next '## ' heading.
    """
    lines: list[str] = []
    capturing = False
    heading_re = re.compile(r"^## *4\.? *Blockers")
    next_heading_re = re.compile(r"^## ")
    for line in checkpoint_text.splitlines():
        # JUSTIFICATION: calling .match() on a locally-compiled re.Pattern, not cross-layer reach.
        if heading_re.match(line):  # pylint: disable=clean-arch-demeter
            capturing = True
            continue
        # JUSTIFICATION: calling .match() on a locally-compiled re.Pattern, not cross-layer reach.
        if next_heading_re.match(line):  # pylint: disable=clean-arch-demeter
            capturing = False
            continue
        if capturing:
            lines.append(line)
    return "\n".join(lines)


_NEXT_SESSION_HEADING = re.compile(r"^##\s*5\.?\s*next\s+session\b", re.IGNORECASE)
_BLOCKERS_HEADING = re.compile(r"^##\s*4\.?\s*blockers\b", re.IGNORECASE)
_ANY_H2 = re.compile(r"^##\s")
_TOP_LEVEL_ITEM = re.compile(r"^(?:[-*+]|\d+[.)])\s+")
_WAIT_LEAD_IN = re.compile(
    r"(?:^|[.!?]\s+)\**\s*(?:waits\s+on\s+you|these\s+wait\s+on\s+[^:]+?)\s*:\**\s*$", re.IGNORECASE
)


def _section_lines(text: str, heading: re.Pattern[str]) -> list[str]:
    """The lines between the first line matching `heading` and the next `## ` heading ([] when there is none)."""
    lines = text.splitlines()
    for index, line in enumerate(lines):
        if heading.match(line.strip()):
            body: list[str] = []
            for after in lines[index + 1 :]:
                if _ANY_H2.match(after):
                    break
                body.append(after)
            return body
    return []


def _collect_item_parts(lines: list[str], start: int, stop_on_prose: bool) -> tuple[list[list[str]], int]:
    """Top-level list items from `lines[start:]` as `(items, index where the scan stopped)`, each item its lines.

    An item is its first line (marker stripped) plus the indented lines that follow it. Blank lines are skipped. A
    non-blank, non-indented, non-list line ends the current item; with `stop_on_prose` it also ends the scan (and is
    NOT consumed), otherwise the scan goes on to the next list item.
    """
    items: list[list[str]] = []
    current: list[str] | None = None
    index = start
    while index < len(lines):
        line = lines[index]
        if not line.strip():
            index += 1
            continue
        if _TOP_LEVEL_ITEM.match(line):
            if current is not None:
                items.append(current)
            current = [_TOP_LEVEL_ITEM.sub("", line, count=1)]
        elif line[0] in " \t":
            if current is not None:
                current.append(line)
        else:
            if stop_on_prose:
                break
            if current is not None:
                items.append(current)
                current = None
        index += 1
    if current is not None:
        items.append(current)
    return items, index


def _flat(parts: list[str]) -> str:
    return " ".join(" ".join(parts).split())


def _collect_items(lines: list[str], start: int, stop_on_prose: bool) -> tuple[list[str], int]:
    """`_collect_item_parts` with each item's lines whitespace-collapsed into one string; empty items dropped."""
    items, index = _collect_item_parts(lines, start, stop_on_prose)
    return [text for text in (_flat(parts) for parts in items) if text], index


_SUB_BULLET = re.compile(r"^\s+[-*+]\s+")
_DECISION_FIELD = re.compile(
    r"^\s+[-*+]\s+(?:\*\*|__|\*|_)?(?:why\s+open|options?|recommend(?:ation)?)\b", re.IGNORECASE
)
_INLINE_FIELD = re.compile(r"\b(?:why\s+open|options?|recommend(?:ation)?)\b[*_]*\s*:", re.IGNORECASE)


def _is_decision_field(line: str) -> bool:
    """True for a sub-bullet that carries a decision field: at its start, or inline after `Context:` on one line."""
    return bool(_DECISION_FIELD.match(line) or (_SUB_BULLET.match(line) and _INLINE_FIELD.search(line)))


def _wait_entry(parts: list[str]) -> dict[str, str] | None:
    """One `Waits on you` item as `{"text", "owner": "YOU"}`, plus `decision_card` when it is a decision card.

    Two forms are accepted. A one-liner (the item, any wrapped continuation lines and any plain sub-bullet detail)
    is collapsed whole into `text`. A decision card is a title (its wrapped lines joined) followed by indented
    `-`/`*`/`+` sub-bullets, one of which is a decision field (Why open, Options, Recommend; a Context sub-bullet
    alone is plain detail, a field may also sit inline after Context on one sub-bullet, and a numbered `1)` line is
    a wrapped continuation, never a field): `text` is the title ALONE so the pages and the brief stay one line per
    item, and `decision_card` is the whole item, one line per row with the sub-bullets' indentation kept, for the
    skill that asks it.
    """
    first_bullet = next((i for i, line in enumerate(parts) if i and _SUB_BULLET.match(line)), None)
    if first_bullet is not None and any(_is_decision_field(line) for line in parts[first_bullet:]):
        title = _strip_emphasis(_flat(parts[:first_bullet]))
        card = "\n".join([title, *(_strip_emphasis(line.rstrip()) for line in parts[first_bullet:])])
        return {"text": title, "owner": "YOU", "decision_card": card} if title else None
    text = _strip_emphasis(_flat(parts))
    return {"text": text, "owner": "YOU"} if text else None


_CODE_SPAN = re.compile(r"(`[^`]*`)")
_EMPHASIS = (
    re.compile(r"\*\*\*(.+?)\*\*\*"),
    re.compile(r"\*\*(.+?)\*\*"),
    re.compile(r"(?<![\w*])\*(?=\S)(.+?)(?<=\S)\*(?![\w*])"),
    re.compile(r"(?<![\w_])__(?=\S)(.+?)(?<=\S)__(?![\w_])"),
    re.compile(r"(?<![\w_])_(?=\S)(.+?)(?<=\S)_(?![\w_])"),
)


def _strip_emphasis(text: str) -> str:
    """`text` without markdown emphasis markers (`**bold**`, `*em*`, `__bold__`, `_em_`), the words kept.

    Code spans are left alone, and a marker inside a word (`snake_case`) or followed by a space (`2 * 3`) is not
    emphasis, so it stays.
    """
    parts = _CODE_SPAN.split(text)
    for index in range(0, len(parts), 2):
        for pattern in _EMPHASIS:
            parts[index] = pattern.sub(r"\1", parts[index])
    return "".join(parts)


def checkpoint_owned_items(text: str) -> list[dict[str, str]]:
    """The checkpoint's owned next items as `{"text", "owner"}`: `YOU` for waits, `AGENT` for Next Session.

    A YOU item written as a decision card (`_wait_entry`) also carries `decision_card`, its full text; `text` is the
    title.

    YOU items are the top-level list items that follow a whole-line `Waits on you:` or `These wait on <name>:`
    lead-in (case-insensitive) inside `## 4. Blockers`; `Waits on you: none`, `No blockers.` and any other prose
    yield nothing. AGENT items are every top-level list item of `## 5. Next Session`. Item text loses its emphasis
    markers
    (`_strip_emphasis`; the words stay), collapses whitespace and is never truncated. Pure: text in, dicts out.
    """
    owned: list[dict[str, str]] = []
    blockers = _section_lines(text, _BLOCKERS_HEADING)
    index = 0
    while index < len(blockers):
        if _WAIT_LEAD_IN.search(blockers[index].strip()):
            found, index = _collect_item_parts(blockers, index + 1, stop_on_prose=True)
            owned.extend(entry for entry in (_wait_entry(parts) for parts in found) if entry)
        else:
            index += 1
    upcoming, _ = _collect_items(_section_lines(text, _NEXT_SESSION_HEADING), 0, stop_on_prose=False)
    owned.extend({"text": _strip_emphasis(item), "owner": "AGENT"} for item in upcoming)
    return owned


def repository_contradictions(repository: str, blockers_text: str, items: list[dict]) -> list[dict]:
    """Detect stale-blocker contradictions for one repository.

    An Item shows a resolved-ish state while the repository's checkpoint still lists its ref as a
    blocker. Mirrors _recon_project_contradictions.
    """
    if not blockers_text:
        return []
    results = []
    for item in items:
        state = item.get("state", "")
        ref = item.get("ref", "")
        if not isinstance(state, str) or not isinstance(ref, str):
            continue
        if not _RESOLVED_STATE_RE.search(state):
            continue
        if not ref:
            continue
        if ref not in blockers_text:
            continue
        results.append(
            {
                "project": repository,
                "ref": ref,
                "checkpoint_says": "listed as a blocker in the latest checkpoint",
                "source_says": f"{state} — {item.get('one_line', '')}",
                "note": ("checkpoint still calls this blocked, but the source shows it resolved — confirm and update"),
            }
        )
    return results


def build_sources_summary(tracks: list[dict]) -> list[dict]:
    """Build the terse per-source summary list embedded in the assembled doc."""
    return [
        {
            "source": track.get("source"),
            "summary": track.get("summary"),
            "ok": track.get("ok", True),
            "count": len(track.get("items", [])),
            "dropped": track.get("dropped", 0),
            "deduped": track.get("deduped", 0),
        }
        for track in tracks
    ]


def assemble(
    since: str,
    generated_at: str,
    sources: list[dict],
    items_by_project: dict[str, list[dict]],
    contradictions: list[dict],
) -> dict:
    """Build the final reconciled document from its parts (mirrors _recon_assemble)."""
    return {
        "since": since,
        "generated_at": generated_at,
        "sources": sources,
        "items_by_project": items_by_project,
        "contradictions": contradictions,
    }


def _urgency_rank(urgency: str) -> int:
    return {"now": 0, "this_week": 1, "fyi": 2}.get(urgency, 3)


def _urgency_label(rank: int) -> str:
    labels = ["now", "this_week", "fyi"]
    return labels[rank] if 0 <= rank < len(labels) else "fyi"


def _render_sources_section(sources: list[dict]) -> list[str]:
    lines = ["Sources:"]
    for src in sources:
        line = f"  {src.get('source')}: {src.get('summary')}"
        if not src.get("ok", True):
            line += "  [FAILED]"
        dropped = src.get("dropped") or 0
        if dropped > 0:
            line += f"  (dropped {dropped} malformed)"
        deduped = src.get("deduped") or 0
        if deduped > 0:
            line += f"  (deduped {deduped} cross-source)"
        lines.append(line)
    lines.append("")
    return lines


def _render_contradictions_section(contradictions: list[dict]) -> list[str]:
    if not contradictions:
        return []
    lines = [f"Contradictions to resolve ({len(contradictions)}):"]
    for c in contradictions:
        lines.append(f"  ⚠ [{c.get('project')}] {c.get('ref')} — {c.get('note')}")
    lines.append("")
    return lines


def _render_item_line(item: dict) -> str:
    suffix = f"({item.get('owner')}, {item.get('urgency')}"
    if item.get("action_needed"):
        suffix += ", action"
    suffix += ")"
    return f"    - {item.get('one_line')}  {suffix}"


def _render_by_repository_section(items_by_project: dict[str, list[dict]]) -> list[str]:
    if not items_by_project:
        return ["  (no activity since the mark — quiet sweep)"]
    ranked = sorted(
        (
            (min((_urgency_rank(i.get("urgency", "fyi")) for i in items), default=3), repository, items)
            for repository, items in items_by_project.items()
        ),
        key=lambda t: t[0],
    )
    lines: list[str] = []
    for rank, repository, items in ranked:
        lines.append(f"● {repository}  [{_urgency_label(rank)}]")
        for item in sorted(items, key=lambda i: _urgency_rank(i.get("urgency", "fyi"))):
            lines.append(_render_item_line(item))
        lines.append("")
    return lines


def render_digest(doc: dict) -> str:
    """Render the terse, most-urgent-first by-repository digest from a reconciled doc.

    Mirrors _recon_print_digest's jq template.
    """
    lines = [
        f"Recon sweep — since {doc.get('since', '')}  (generated {doc.get('generated_at', '')})",
        "",
    ]
    lines.extend(_render_sources_section(doc.get("sources", [])))
    lines.extend(_render_contradictions_section(doc.get("contradictions", [])))
    lines.append("By repository (most urgent first):")
    lines.append("")
    lines.extend(_render_by_repository_section(doc.get("items_by_project", {})))
    lines.append("Ask /borg-link to catch you up for the full morning link-up: reconcile, Yours-vs-Mine action lists,")
    lines.append("and a recommended parallel kickoff batch.")
    return "\n".join(lines)
