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
OLD = "https://github.com/o/r/pull/9"
MADE = "https://github.com/o/r/pull/7"


def _result_entry(*blocks, ts=T):
    return {"type": "user", "timestamp": ts, "message": {"content": list(blocks)}}


def _block(text, ident="t", is_error=False):
    return {"type": "tool_result", "tool_use_id": ident, "content": text, "is_error": is_error}


def test_a_tool_result_keeps_its_return_time_whatever_its_text_or_status():
    entry = _result_entry(_block("boom", "t", is_error=True), _block("fine", "u"), _block(5, "v"))
    tr = parse.parse_transcript([entry], "k")
    assert tr.results == dict.fromkeys("tuv", (parse.parse_ts(T), ()))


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
        {"type": "pr-link", "timestamp": "2026-11-27T10:03:00Z", "prUrl": MADE},
        {"type": "attachment"},
    ]
    tr = parse.parse_transcript(entries, "k")
    assert [a.msg_id for a in tr.assists] == ["u1"]
    assert len(tr.boundaries) == 1 and set(tr.results) == {"t"} and "t2" not in tr.results


def test_malformed_entries_raise_a_named_error_and_other_lines_are_skipped():
    ok = {"type": "assistant", "timestamp": "2026-11-27T10:00:00Z", "message": {"id": "a", "model": "m", "usage": {}}}
    assert len(parse.parse_transcript([[], "x", 5, None, {"type": ["a"]}, ok], "k").assists) == 1
    for bad in (
        {**ok, "timestamp": 12345},
        {**ok, "message": {**ok["message"], "usage": []}},
        {**ok, "message": {**ok["message"], "usage": {"cache_creation": [1]}}},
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
        {"type": "user", "timestamp": junk, "message": {"content": [{"type": "tool_result"}]}},
        {"type": "system", "timestamp": junk, "subtype": "init"},
        {"type": "pr-link", "timestamp": junk, "prUrl": MADE},
        {"type": "assistant", "timestamp": 7, "message": {"id": "a", "model": "<synthetic>", "usage": {}}},
    ]
    tr = parse.parse_transcript(unread, "k")
    assert (tr.assists, tr.results, tr.boundaries) == ([], {}, [])


def _urls(text: str) -> tuple[str, ...]:
    return parse.parse_transcript([_result_entry(_block(text))], "k").results["t"][1]


def test_a_result_keeps_the_pr_urls_it_printed_once_each():
    text = f"remote: \n{MADE}\nhttps://github.com/o/r/pull/8\n{MADE}\nsee https://example.com/pull/1"
    assert _urls(text) == (MADE, "https://github.com/o/r/pull/8")
    assert _urls("no url here") == ()


def test_a_failed_result_loses_only_the_already_exists_url():
    text = f'{MADE}\nfailed checks\na pull request for branch "b" into branch "main" already exists:\n{OLD}\n'
    assert _urls(text) == (MADE,)
    block = _block(text, is_error=True)
    assert parse.parse_transcript([_result_entry(block)], "k").results["t"][1] == (MADE,)
    assert _urls(f"{MADE}\nX build failed") == (MADE,)


def test_already_exists_drops_every_copy_of_that_url_but_not_a_longer_number():
    longer = "https://github.com/o/r/pull/90"
    assert _urls(f'already exists:\n{OLD}\n{{"url":"{OLD}"}}\n{longer}') == (longer,)


def test_other_already_exists_lines_do_not_name_a_pr():
    """Round-3 finding 2: a URL after an unrelated `already exists` is a new PR, not an old one."""
    for text in (
        f"fatal: a branch named 'feat' already exists\n{MADE}",
        f"mkdir: dir already exists\n\n{MADE}",
        f"already exists\nnote\n{MADE}",
        f"already exists: no\n{MADE}",
        f"already exists:\n\n{MADE}",
    ):
        assert _urls(text) == (MADE,)


def test_the_already_exists_url_may_follow_the_colon_on_the_same_line_or_the_next():
    for text in (f"already exists: {OLD}", f"already exists:\r\n{OLD}", f"x already exists:\n{OLD}\n"):
        assert _urls(text) == ()


def test_tool_use_marks_a_bash_call_that_runs_gh_pr_create():
    def use(name, command, args=None):
        block = {"type": "tool_use", "id": "i", "name": name, "input": {"command": command} if args is None else args}
        return parse._tool(block)  # pylint: disable=protected-access

    assert use("Bash", "gh pr create --fill").pr and use("Bash", "git push && gh pr new").pr
    assert not use("Bash", "gh pr view 5").pr and not use("Bash", "grep 'gh pr create' docs").pr
    assert not use("Read", "gh pr create").pr
    assert not use("Bash", "", args=[]).pr and not use("Bash", "", args={"command": 5}).pr
