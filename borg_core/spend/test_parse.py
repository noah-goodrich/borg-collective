"""The classifier ports, PR detection and entry reduction."""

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


@pytest.mark.parametrize(
    "command,expected",
    [
        ("gh pr create --title x", True),
        ("gh api -X POST repos/o/r/pulls -f title=x", True),
        ("gh api repos/o/r/pulls -f title=x", True),
        ("gh api repos/o/r/pulls/5/merge -X PUT", False),
        ("gh api repos/o/r/pulls?state=open", False),
        ("git push", False),
        ("cd /x && gh pr create --title y", True),
        ("run-in /x gh pr create --title y", True),
        ("mk() { gh pr create --title $1; }; mk a", True),
        ("grep -n 'gh pr create' notes.md", False),
        ("echo gh pr create", False),
        ("cat <<'EOF' > note.md\ngh pr create --title x\nEOF", False),
        ("cat <<'EOF'\nhello\nEOF\ngh pr create --title x", True),
        ("echo gh api repos/o/r/pulls -f title=x", False),
        ("gh api -X GET repos/o/r/pulls -f state=open", False),
        ("gh api --method GET repos/o/r/pulls -F state=open", False),
        ("gh api --method post repos/o/r/pulls -f title=x", True),
        ('grep -rnE "gh pr view|gh pr create" docs', False),
        ('grep "(gh pr create)" x', False),
        ('echo "a; gh pr create"', False),
        ("echo 'a && gh pr create' | cat", False),
        ("env GH_TOKEN=x gh pr create", True),
        ("timeout 60 gh pr create", True),
        ("sudo gh pr create", True),
        ("/opt/homebrew/bin/gh pr create", True),
        ("bash -c 'gh pr create -t x'", True),
        ('sh -c "gh pr create -t x"', True),
        ("zsh -c 'cd /x; gh pr create'", True),
        ("bash -lc 'echo hi'", False),
        ('FOO="a b" gh pr create', True),
        ("FOO='a b' BAR=1 gh pr create", True),
        ("nohup gh pr create &", True),
        ("gh pr create 2>&1 | tail -3", True),
        ("make test && gh pr create --fill", True),
        ("x=$(gh pr create --fill)", True),
        ("gh pr view 5 && gh pr checks 5", False),
        ("gh api -X PATCH repos/o/r/pulls/5 -f state=closed; gh api repos/o/r/pulls -f title=x", True),
        ("gh api -X POST repos/o/r/issues -f title=x; gh api repos/o/r/pulls", False),
        ("gh api -X GET repos/o/r/pulls -f a=b; gh api repos/o/r/pulls -f title=x", True),
        ("gh api repos/o/r/pulls -f title=x -X GET", False),
        ("bash <<'EOF'\ngh pr create --title x\nEOF", True),
        ("ssh host <<EOF\ngh pr create --title x\nEOF", True),
        ("cat > f.sh <<EOF\ngh pr create\nEOF", False),
        ("echo done # gh pr create", False),
    ],
)
def test_makes_pr(command, expected):
    assert parse.makes_pr(command) is expected


def test_failed_tool_result_keeps_its_time_but_drops_its_urls():
    url = "https://github.com/o/r/pull/9"
    block = {"type": "tool_result", "tool_use_id": "t", "content": f"already exists: {url}", "is_error": True}
    ok = {**block, "tool_use_id": "u", "is_error": False}
    entry = {"type": "user", "timestamp": "2026-11-27T10:00:05Z", "message": {"content": [block, ok]}}
    tr = parse.parse_transcript([entry], "k")
    assert tr.results["t"] == (parse.parse_ts("2026-11-27T10:00:05Z"), "")
    assert url in tr.results["u"][1]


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
    assert len(tr.boundaries) == 1 and tr.results["t"][1] == "" and "t2" not in tr.results
    assert tr.pr_links == []


def _result_entry(*blocks):
    return {"type": "user", "timestamp": "2026-11-27T10:00:05Z", "message": {"content": list(blocks)}}


def test_failed_result_loses_only_the_already_exists_url():
    made, old = "https://github.com/o/r/pull/7", "https://github.com/o/r/pull/9"
    text = f"{made}\nfailed checks\na pull request for branch \"b\" into branch \"main\" already exists:\n{old}\n"
    block = {"type": "tool_result", "tool_use_id": "t", "content": text, "is_error": True}
    tr = parse.parse_transcript([_result_entry(block)], "k")
    assert made in tr.results["t"][1] and old not in tr.results["t"][1]
    red_ci = {**block, "tool_use_id": "u", "content": f"{made}\nX build failed"}
    assert made in parse.parse_transcript([_result_entry(red_ci)], "k").results["u"][1]


def test_malformed_entries_raise_a_named_error_and_other_lines_are_skipped():
    ok = {"type": "assistant", "timestamp": "2026-11-27T10:00:00Z", "message": {"id": "a", "model": "m", "usage": {}}}
    assert len(parse.parse_transcript([[], "x", 5, None, {"type": ["a"]}, ok], "k").assists) == 1
    for bad in (
        {**ok, "timestamp": 12345},
        {**ok, "message": {**ok["message"], "usage": []}},
        {**ok, "message": {**ok["message"], "usage": {"cache_creation": [1]}}},
        {"type": "pr-link", "timestamp": {"a": 1}, "prUrl": "https://github.com/o/r/pull/1"},
    ):
        with pytest.raises(parse.TranscriptError):
            parse.parse_transcript([bad], "k")
