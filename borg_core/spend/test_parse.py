"""The classifier ports, `pr-link` and `already exists` records, and entry reduction."""

from __future__ import annotations

import pytest

from borg_core.spend import parse


@pytest.mark.parametrize(
    "command,kind",
    [
        ("gh pr checks 5 --watch", "Bash:wait-ci"),
        ("until gh run view; do sleep 5; done", "Bash:wait-ci"),
        ("make test", "Bash:test"),
        ("cd /Users/x/.local/state/borg/worktrees/r/b; pytest -q", "Bash:test"),
        ("gh pr view 5", "Bash:gh"),
        ("git -C /x commit -q -m y", "Bash:git"),
        ("grep -n foo bar.txt", "Bash:read"),
        ("echo hi", "Bash:other"),
    ],
)
def test_bash_kind(command, kind):
    assert parse.bash_kind(command) == kind


T = "2026-11-27T10:00:05Z"


def _result_entry(*blocks, ts=T):
    return {"type": "user", "timestamp": ts, "message": {"content": list(blocks)}}


def _block(text, ident="t", is_error=False):
    return {"type": "tool_result", "tool_use_id": ident, "content": text, "is_error": is_error}


def test_a_tool_result_keeps_its_return_time_whatever_its_text_or_status():
    entry = _result_entry(_block("boom", "t", is_error=True), _block("fine", "u"), _block(5, "v"))
    tr = parse.parse_transcript([entry], "k")
    assert tr.results == dict.fromkeys("tuv", parse.parse_ts(T))


def test_parse_ts_variants():
    assert parse.parse_ts("2026-11-27T10:00:00Z") == parse.parse_ts("2026-11-27T10:00:00")
    assert parse.parse_ts("2026-11-27T12:00:00+02:00") == parse.parse_ts("2026-11-27T10:00:00Z")


def test_parse_transcript_reads_only_what_it_needs():
    entries = [
        {
            "type": "assistant",
            "timestamp": "2026-11-27T10:00:00Z",
            "uuid": "u1",
            "message": {"model": "m", "usage": {}},
        },
        {
            "type": "assistant",
            "timestamp": "2026-11-27T10:00:01Z",
            "message": {"id": "a", "model": "<synthetic>", "usage": {}},
        },
        {"type": "assistant", "timestamp": "2026-11-27T10:00:02Z", "message": {"id": "b", "model": "m"}},
        {"type": "user", "timestamp": "2026-11-27T10:01:00Z", "isCompactSummary": True, "message": {"content": "x"}},
        {
            "type": "user",
            "timestamp": "2026-11-27T10:02:00Z",
            "message": {"content": [{"type": "tool_result", "tool_use_id": "t", "content": 5}]},
        },
        {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t2", "content": "x"}]}},
        {"type": "pr-link", "timestamp": "2026-11-27T10:03:00Z", "prUrl": "not a url"},
        {"type": "attachment"},
    ]
    tr = parse.parse_transcript(entries, "k")
    assert [a.msg_id for a in tr.assists] == ["u1"]
    assert len(tr.boundaries) == 1 and set(tr.results) == {"t"} and "t2" not in tr.results
    assert tr.pr_links == [] and tr.exists == []


def test_malformed_entries_raise_a_named_error_and_other_lines_are_skipped():
    ok = {"type": "assistant", "timestamp": "2026-11-27T10:00:00Z", "message": {"id": "a", "model": "m", "usage": {}}}
    assert len(parse.parse_transcript([[], "x", 5, None, {"type": ["a"]}, ok], "k").assists) == 1
    for bad in (
        {**ok, "timestamp": 12345},
        {**ok, "message": {**ok["message"], "usage": []}},
        {**ok, "message": {**ok["message"], "usage": {"cache_creation": [1]}}},
        {"type": "pr-link", "timestamp": {"a": 1}, "prUrl": "https://github.com/o/r/pull/1"},
        {"type": "pr-link", "timestamp": "yesterday", "prUrl": "https://github.com/o/r/pull/1"},
        _result_entry(_block("x"), ts="soon"),
        {"type": "user", "timestamp": "soon", "isCompactSummary": True, "message": {"content": "x"}},
        {"type": "system", "timestamp": "soon", "subtype": "compact_boundary"},
    ):
        with pytest.raises(parse.TranscriptError):
            parse.parse_transcript([bad], "k")


def test_a_malformed_timestamp_on_an_entry_the_report_does_not_read_is_ignored():
    """Round-3 finding 5: only an entry the report reads can be an input error."""
    junk = "not a time"
    unread = [
        {"type": "assistant", "timestamp": junk, "message": {"id": "a", "model": "<synthetic>", "usage": {}}},
        {"type": "assistant", "timestamp": junk, "message": {"id": "a", "model": "m"}},
        {"type": "user", "timestamp": junk, "message": {"content": "plain prompt"}},
        {"type": "user", "timestamp": junk, "message": {"content": [{"type": "text", "text": "x"}]}},
        {"type": "system", "timestamp": junk, "subtype": "init"},
        {"type": "pr-link", "timestamp": junk, "prUrl": "not a url"},
        {"type": "pr-link", "timestamp": junk},
        {"type": "assistant", "timestamp": 7, "message": {"id": "a", "model": "<synthetic>", "usage": {}}},
    ]
    tr = parse.parse_transcript(unread, "k")
    assert (tr.assists, tr.results, tr.boundaries, tr.pr_links, tr.exists) == ([], {}, [], [], [])


def test_pr_link_records_are_kept_by_url_with_their_time():
    url = "https://github.com/o/r/pull/7"
    tr = parse.parse_transcript([{"type": "pr-link", "timestamp": T, "prNumber": 7, "prUrl": url}], "k")
    assert tr.pr_links == [(parse.parse_ts(T), url)]


def test_already_exists_message_names_the_older_pr_after_the_colon():
    old = "https://github.com/o/r/pull/9"
    msg = f'a pull request for branch "b" into branch "main" already exists:\n{old}\n'
    for text in (msg, f"already exists: {old}", f"x\r\nalready exists:\r\n{old}"):
        tr = parse.parse_transcript([_result_entry(_block(text))], "k")
        assert tr.exists == [(parse.parse_ts(T), old)]


def test_other_already_exists_lines_do_not_name_a_pr():
    """Round-3 finding 2: a URL after an unrelated `already exists` is a new PR, not an old one."""
    made = "https://github.com/o/r/pull/13"
    for text in (
        f"fatal: a branch named 'feat' already exists\n{made}",
        f"mkdir: dir already exists\n\n{made}",
        f"already exists\nnote\n{made}",
        f"already exists: no\n{made}",
        f"already exists:\n\n{made}",
    ):
        assert parse.parse_transcript([_result_entry(_block(text))], "k").exists == []
