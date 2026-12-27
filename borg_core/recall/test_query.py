"""Tier 1 tests for the recall query (AC 4 and 6): deadlines, the window retry, the df refusal, caps, ``show``."""

from __future__ import annotations

import hashlib
import json
import os
import sqlite3
import time
from pathlib import Path

import pytest

from borg_core.recall import archive, catalog, query, sync


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path / "cache"))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    monkeypatch.delenv(archive.ENV_SWITCH, raising=False)


def _line(uuid: str, text: str, role: str = "user") -> str:
    content = text if role == "user" else [{"type": "text", "text": text}]
    body = {"type": role, "uuid": uuid, "timestamp": "2026-12-01T00:00:00.000Z", "message": {"content": content}}
    return json.dumps(body) + "\n"


def _uuid(session: str, i: int) -> str:
    h = hashlib.md5(f"{session}{i}".encode(), usedforsecurity=False).hexdigest()
    return f"{h[:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:]}"


def _session(project: str, session: str, texts: list[str], *, age_s: float = 0.0) -> Path:
    path = archive.archive_dir() / project / f"{session}.jsonl@1{len(session)}"
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [_line(_uuid(session, i), t, "user" if i % 2 == 0 else "assistant") for i, t in enumerate(texts)]
    path.write_text("".join(lines), encoding="utf-8")
    when = time.time_ns() - int(age_s * 10**9)
    os.utime(path, ns=(when, when))
    return path


def _build() -> sqlite3.Connection:
    sync.rebuild()
    return catalog.connect(catalog.db_path())


def test_and_query_returns_ranked_cards() -> None:
    _session("-proj-a", "s1", ["we retire cairn today", "cairn is retired now"])
    _session("-proj-b", "s2", ["nothing relevant here", "unrelated"])
    result = query.search(_build(), "cairn retire")
    assert result.path == "ranked"
    assert not result.relaxed
    assert {h.session for h in result.hits} == {"s1"}
    assert all(len(h.pointer) == 12 for h in result.hits)


def test_zero_hits_retries_with_or_and_says_so() -> None:
    _session("-proj-a", "s1", ["alpha only here", "beta lives elsewhere"])
    result = query.search(_build(), "alpha gamma")
    assert result.relaxed
    assert result.hits
    assert "matched any term" in query.render(result, "alpha gamma", 0.01)


def test_few_and_hits_are_topped_up_with_any_term_hits_after_them() -> None:
    _session("-proj-a", "s1", ["trial signup email password account", "ok"])
    _session("-proj-b", "s2", ["the enterprise trial account exists with a key pair", "done"])
    result = query.search(_build(), "trial signup email password account")
    assert [h.session for h in result.hits][0] == "s1"
    assert {"s1", "s2"} <= {h.session for h in result.hits}
    assert result.relaxed
    assert "matched any term" in query.render(result, "trial signup email password account", 0.01)


def test_five_and_hits_are_not_relaxed() -> None:
    for i in range(5):
        _session("-proj-a", f"s{i}", ["alpha beta here", "ok"])
    _session("-proj-b", "other", ["alpha alone", "ok"])
    result = query.search(_build(), "alpha beta")
    assert not result.relaxed
    assert {h.session for h in result.hits} == {f"s{i}" for i in range(5)}


def test_tripped_query_deadline_gives_window_retry_and_header() -> None:
    _session("-proj-a", "s1", [f"borg note {i}" for i in range(40)])
    result = query.search(_build(), "borg note", query_deadline_s=0.0, progress_every=1)
    assert result.path == "window"
    assert result.hits
    assert "window" in query.render(result, "borg note", 0.01).splitlines()[0]


def test_window_retry_that_also_trips_returns_newest_five() -> None:
    _session("-proj-a", "s1", [f"borg note {i}" for i in range(40)])
    result = query.search(_build(), "borg note", query_deadline_s=0.0, window_deadline_s=0.0, progress_every=1)
    assert result.path == "newest"
    assert 0 < len(result.hits) <= 5
    ids = [h.id for h in result.hits]
    assert ids == sorted(ids, reverse=True)
    assert "newest" in query.render(result, "borg note", 0.01).splitlines()[0]


def test_window_retry_only_looks_at_recent_rows(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(query, "WINDOW_ROWS", 10)
    _session("-proj-a", "old", ["borg note ancient"] * 1 + ["filler"] * 30)
    _session("-proj-a", "new", ["borg note recent", "filler"] * 20, age_s=-10)
    result = query.search(_build(), "borg note", query_deadline_s=0.0, progress_every=1)
    assert result.path == "window"
    assert {h.session for h in result.hits} == {"new"}


def test_output_never_exceeds_five_hits_or_2kb() -> None:
    for n in range(8):
        _session(f"-proj-{'x' * 80}{n}", f"s{n}", ["borg note " + "long text " * 200] * 4)
    result = query.search(_build(), "borg note")
    text = query.render(result, "borg note", 0.01)
    assert len(result.hits) <= 5
    assert len(text.encode()) <= 2048


def test_each_session_keeps_at_most_two_hits() -> None:
    _session("-proj-a", "s1", ["borg note"] * 6)
    result = query.search(_build(), "borg note")
    assert len(result.hits) == 2


def test_calling_session_is_excluded_and_filters_apply() -> None:
    _session("-proj-a", "me", ["borg note mine"])
    _session("-proj-b", "other", ["borg note theirs", "borg note reply"])
    conn = _build()
    assert {h.session for h in query.search(conn, "borg note", session="me").hits} == {"other"}
    assert {h.session for h in query.search(conn, "borg note", repo="proj-a").hits} == {"me"}
    assert {h.role for h in query.search(conn, "borg note", role="assistant").hits} == {"assistant"}
    assert not query.search(conn, "borg note", since="2027-01-01").hits


def _broad_corpus() -> sqlite3.Connection:
    _session("-proj-a", "s1", ["common word here"] * 30 + ["rare zebra"])
    return _build()


def test_single_term_over_five_percent_df_is_refused_unranked() -> None:
    conn = _broad_corpus()
    statements: list[str] = []
    conn.set_trace_callback(statements.append)
    result = query.search(conn, "common")
    assert result.path == "refused"
    assert result.refused_term == "common"
    assert result.matches == 30
    assert 0 < len(result.hits) <= 5
    ids = [h.id for h in result.hits]
    assert ids == sorted(ids, reverse=True)
    assert not any("rank" in s.lower() or "bm25" in s.lower() for s in statements)
    assert "--since" in query.render(result, "common", 0.01)


def test_refusal_reads_term_df_not_the_live_vocabulary() -> None:
    conn = _broad_corpus()
    statements: list[str] = []
    conn.set_trace_callback(statements.append)
    query.search(conn, "common")
    assert any("term_df" in s for s in statements)
    assert not any("fts5vocab" in s.lower() or "records_vocab" in s for s in statements)


def test_rare_single_term_and_multiword_queries_are_not_refused() -> None:
    conn = _broad_corpus()
    assert query.search(conn, "zebra").path == "ranked"
    assert query.search(conn, "common word").path == "ranked"


def test_refusal_stems_the_term_like_fts5() -> None:
    conn = _broad_corpus()
    assert query.search(conn, "commons").path == "refused"


def test_show_resolves_a_pointer_with_prompt_and_reply() -> None:
    _session("-proj-a", "s1", ["what is the answer", "the answer is zebra", "thanks"])
    conn = _build()
    hit = query.search(conn, "zebra").hits[0]
    text = query.show(conn, hit.pointer)
    assert "the answer is zebra" in text
    assert "what is the answer" in text
    assert "s1.jsonl" in text.splitlines()[0]
    assert len(text.encode()) <= 4096


def test_show_unknown_pointer_and_cap() -> None:
    _session("-proj-a", "s1", ["q", "zebra " + "x" * 9000])
    conn = _build()
    assert "no record" in query.show(conn, "deadbeef0000").lower()
    hit = query.search(conn, "zebra").hits[0]
    assert len(query.show(conn, hit.pointer).encode()) <= 4096


def test_a_filtered_single_term_is_ranked_not_refused() -> None:
    conn = _broad_corpus()
    result = query.search(conn, "common", since="2026-01-01")
    assert result.path == "ranked"
    assert result.hits
