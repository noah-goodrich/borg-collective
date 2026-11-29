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
        # command substitution, bare or in double quotes, is run
        ('url="$(gh pr create --fill)"', True),
        ('echo "$(gh pr create --fill)"', True),
        ("echo `gh pr create --fill`", True),
        ('echo "`gh pr create --fill`"', True),
        ("echo '$(gh pr create)'", False),
        ("echo '`gh pr create`'", False),
        ('echo "\\$(gh pr create)"', False),
        ('x="$(echo "a)" && gh pr create)"', True),
        # here-strings and arithmetic are not heredocs
        ("bash <<< 'gh pr create'", True),
        ('sh <<< "gh pr create --fill"', True),
        ("cat <<< 'gh pr create'", False),
        ("echo $((1<<2)); gh pr create", True),
        ('echo "$((1<<2))"\ngh pr create', True),
        ("((x = 1<<2)); gh pr create", True),
        # wrappers, and the values their options take
        ("exec gh pr create", True),
        ("exec -a x gh pr create", True),
        ("nice gh pr create", True),
        ("nice -n 5 gh pr create", True),
        ("nice -5 gh pr create", True),
        ("xargs gh pr create", True),
        ("xargs -n1 gh pr create", True),
        ("xargs -I {} gh pr create --title {}", True),
        ("eval gh pr create --fill", True),
        ('eval "gh pr create --fill"', True),
        ("sudo -u bot gh pr create", True),
        ("sudo -u gh pr create", False),
        ("sudo -- gh pr create", True),
        ("timeout -s KILL 60 gh pr create", True),
        ("timeout --signal=KILL 60 gh pr create", True),
        ("timeout -k 5 60 gh pr create", True),
        ("env -u FOO gh pr create", True),
        ("env -i A=1 gh pr create", True),
        ("env -u gh echo pr create", False),
        # options before -c, and combined flags
        ('bash -o pipefail -c "gh pr create"', True),
        ('bash -ec "gh pr create"', True),
        ('bash -lc "gh pr create"', True),
        ('sh -e -c "gh pr create"', True),
        ('bash --norc -c "gh pr create"', True),
        ('bash -o pipefail -c "echo hi"', False),
        ("bash -o pipefail build.sh", False),
        ("ssh host 'gh pr create'", True),
        ("ssh -p 22 host gh pr create --fill", True),
        ("ssh host ls", False),
        # gh pr new is gh pr create; global flags may come first
        ("gh pr new", True),
        ("gh pr new --fill", True),
        ("gh -R o/r pr create", True),
        ("gh --repo o/r pr new", True),
        ("gh pr -R o/r create", True),
        ("gh -R o/r pr view 5", False),
        ("gh pr view new", False),
        ("gh pr list --search create", False),
        # a heredoc piped into a shell is run
        ("cat <<EOF | bash\ngh pr create --fill\nEOF", True),
        ("cat <<'EOF' | sh -s\ngh pr create\nEOF", True),
        ("cat <<EOF | tee f\ngh pr create\nEOF", False),
        ("cat <<EOF | grep x\ngh pr create\nEOF", False),
        ("echo 'gh pr create' | bash", True),
        ("echo 'gh pr create' | cat", False),
        # a leading `&` is a separator, not a redirection
        ("&gh pr create", True),
        ("echo hi &gh pr create", True),
        ("echo hi 2>&1; gh pr create", True),
    ],
)
def test_makes_pr(command, expected):
    assert parse.makes_pr(command) is expected


def test_failed_tool_result_keeps_its_time_but_drops_its_urls():
    url = "https://github.com/o/r/pull/9"
    block = {"type": "tool_result", "tool_use_id": "t", "content": f"already exists: {url}", "is_error": True}
    ok = {**block, "tool_use_id": "u", "is_error": False}  # a chain that went on past the failure exits 0
    entry = {"type": "user", "timestamp": "2026-11-27T10:00:05Z", "message": {"content": [block, ok]}}
    tr = parse.parse_transcript([entry], "k")
    assert tr.results["t"] == (parse.parse_ts("2026-11-27T10:00:05Z"), "")
    assert tr.results["u"][1] == ""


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
    text = f'{made}\nfailed checks\na pull request for branch "b" into branch "main" already exists:\n{old}\n'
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


def test_already_exists_url_must_follow_on_the_same_line_or_the_next():
    made, old = "https://github.com/o/r/pull/8", "https://github.com/o/r/pull/9"
    same = parse.parse_transcript([_result_entry(_block(f"a pull request already exists: {old}"))], "k")
    assert same.results["t"][1] == ""
    nxt = parse.parse_transcript([_result_entry(_block(f'... already exists:\n{old}\n{made}'))], "k")
    assert made in nxt.results["t"][1] and old not in nxt.results["t"][1]
    # an unrelated message must not erase a real new URL that happens to follow it after a blank line or more
    far = parse.parse_transcript([_result_entry(_block(f"mkdir: dir already exists\n\n{made}"))], "k")
    assert made in far.results["t"][1]
    far = parse.parse_transcript([_result_entry(_block(f"dir already exists\nnote\n{made}"))], "k")
    assert made in far.results["t"][1]


def test_already_exists_drops_every_copy_of_that_url_but_not_a_longer_number():
    old, other = "https://github.com/o/r/pull/9", "https://github.com/o/r/pull/90"
    text = f'already exists:\n{old}\n{{"url":"{old}"}}\n{other}'
    got = parse.parse_transcript([_result_entry(_block(text, is_error=False))], "k").results["t"][1]
    assert old + '"' not in got and got.count(other) == 1 and f"{old}\n" not in got


def _block(text, is_error=False):
    return {"type": "tool_result", "tool_use_id": "t", "content": text, "is_error": is_error}


def test_tool_use_flags_a_missed_wrapper_as_maybe_but_not_a_found_create_or_a_mention():
    def use(command):
        block = {"type": "tool_use", "id": "i", "name": "Bash", "input": {"command": command}}
        return parse._tool(block)  # pylint: disable=protected-access

    assert use("gh pr create").pr and not use("gh pr create").maybe
    missed = use("script -q /dev/null gh pr create --fill")
    assert not missed.pr and missed.maybe
    assert use("tmux send-keys 'gh pr new' Enter").maybe
    assert not use("make test").maybe and not use("echo ghost; pr creation").maybe
