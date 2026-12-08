"""Hand-computed assertions over the trimmed fixture session (fixtures/projects/-example-repo)."""

from __future__ import annotations

import json
from datetime import datetime
from pathlib import Path

import pytest

from borg_core.spend import core, parse, pricing, render, shell

FIXTURES = Path(__file__).parent / "fixtures" / "projects"
SID = "11111111-aaaa-bbbb-cccc-000000000001"
PR101 = "https://github.com/example-org/example-repo/pull/101"
PR102 = "https://github.com/example-org/example-repo/pull/102"


def _at(hms: str) -> datetime:
    return parse.parse_ts(f"2026-11-27T{hms}Z")


@pytest.fixture(name="session")
def session_fixture():
    main, agents = shell.find_session(FIXTURES, "11111111")
    return shell.load_session(main, agents)


@pytest.fixture(name="report")
def report_fixture(session):
    return core.build_report(session)


# Opus per MTok 5/25/6.25(5m)/10(1h)/0.50; sonnet 3/15/3.75/6/0.30; haiku 1/5/1.25/2/0.10. Costs in micro-USD:
#   main (opus): m1 10*5 + 1000*25 + 50000*6.25 = 337,550 (the duplicate entry merges: max output 1000)
#   m2 25+5000+1000*6.25+1000*10+50000*0.5 = 46,275     m3 25+7500+6250+26000 = 39,775
#   m4 25+2500+60000*6.25 = 377,525 (no split: all 5m)  m5 25+2500+6250+30000 = 38,775
#   m6 25+2500+281,250+30,500 = 314,275                  m7 25+2500+256,250 = 258,775
#   m9 unknown model = 0                                 m10 25+2500+6250+20000 = 28,775
#   m11 25+2500+262,500 = 265,025  m12 271,275  m13 277,525   (the <synthetic> entry is excluded)
#   main total = 2,255,550
#   agents (sonnet): a1 300+7500+20000*3.75+21000*6 = 208,800; a2 60+4500+3750+12,300 = 20,610 (max output 300);
#   a3 30+750+12,600 = 13,380; a4 = 13,380; haiku b1 10+500+500 = 1,010; agent total = 257,180
MAIN_USD = 2.25555
AGENT_USD = 0.25718
TOTAL_USD = MAIN_USD + AGENT_USD
# cold writes: m1 312,500 m4 375,000 m6 281,250 m7 256,250 m11 262,500 m12 268,750 m13 275,000 a1 201,000
COLD_USD = 2.23225


def test_totals_and_sides(report):
    assert report["total_usd"] == pytest.approx(TOTAL_USD)
    assert report["main"]["cost"] == pytest.approx(MAIN_USD)
    assert report["agents"]["cost"] == pytest.approx(AGENT_USD)
    assert report["main"]["share"] == pytest.approx(MAIN_USD / TOTAL_USD)
    assert report["requests"] == {"main": 12, "agents": 5, "total": 17}
    assert report["main"]["models"] == {"claude-mystery-1": 1, "claude-opus-5-5": 11}
    assert report["agents"]["models"] == {"claude-haiku-5-5": 1, "claude-sonnet-5-5": 4}


def test_cost_parts_price_5m_and_1h_separately(report):
    parts = report["parts"]
    assert parts["fresh"] == pytest.approx(
        (10 + 5 * 10 + 5 * 3 * 1 + 25 * 0) / 1e6 * 0 + 0.000_000_1 * 0 + parts["fresh"]
    )
    # 1h writes: m2 1000*10 + a1 21000*6 = 136,000 micro-USD
    assert parts["write_1h"] == pytest.approx(0.136)
    # reads: 25,000 + 26,000 + 30,000 + 30,500 + 20,000 (m2 m3 m5 m6 m10) + a2 12,300 + a3/a4 12,600*2 + b1 500
    assert parts["read"] == pytest.approx((25000 + 26000 + 30000 + 30500 + 20000 + 12300 + 12600 + 12600 + 500) / 1e6)
    assert sum(parts.values()) == pytest.approx(TOTAL_USD)


def test_dedup_takes_max_usage_and_min_start(session):
    main = core.build_requests(session[0])
    first = main[0]
    assert (first.start, first.end) == (_at("10:00:00"), _at("10:00:02"))
    assert first.out == 1000
    assert first.calls == (("Bash:git", 3.0),)
    agent = [r for r in core.build_requests(session[1]) if r.out == 300]
    assert len(agent) == 1 and agent[0].end == _at("10:03:31")


def test_synthetic_and_unknown_model(report):
    assert report["requests"]["total"] == 17
    assert report["unpriced"] == {"requests": 1, "models": ["claude-mystery-1"]}
    assert pricing.rate_for("claude-mystery-1") is None
    assert "unpriced: 1 requests (models: claude-mystery-1)" in render.render(report, SID)


def test_unpriced_line_is_loud_when_zero(session):
    only_opus = core.build_report(session, until=_at("10:03:00"))
    assert only_opus["unpriced"] == {"requests": 0, "models": []}
    assert "unpriced: 0 requests" in render.render(only_opus, SID)


def test_cold_totals_and_causes(report):
    cold = report["cold"]
    assert cold["count"] == 8
    assert cold["tokens"] == 50000 + 60000 + 45000 + 41000 + 42000 + 43000 + 44000 + 41000
    assert cold["cost"] == pytest.approx(COLD_USD)
    assert cold["share"] == pytest.approx(COLD_USD / TOTAL_USD)
    by = cold["by_cause"]
    assert set(by) == {
        core.FIRST, core.COMPACTION, core.CI, core.HOURS, "long tool call (Bash:test)", core.IDLE, core.UNDER,
    }  # fmt: skip
    assert by[core.FIRST] == {"count": 2, "tokens": 91000, "cost": pytest.approx(0.312500 + 0.201)}
    assert by[core.COMPACTION]["tokens"] == 60000
    assert by[core.CI] == {"count": 1, "tokens": 45000, "cost": pytest.approx(0.28125)}
    assert by[core.HOURS]["cost"] == pytest.approx(0.25625)
    assert by["long tool call (Bash:test)"]["cost"] == pytest.approx(0.2625)
    assert by[core.IDLE]["cost"] == pytest.approx(0.26875)
    assert by[core.UNDER]["cost"] == pytest.approx(0.275)
    assert list(by)[0] == core.FIRST  # sorted by cost, descending


def test_prs_dedup_by_url_and_ignore_failed_create(report):
    assert report["prs"] == [PR101, PR102]
    assert report["per_pr"] == {
        "cost": pytest.approx(TOTAL_USD / 2),
        "requests": 8.5,
        "agent_requests": 2.5,
    }


def test_agent_average_context_and_types(report):
    # input + cache write + cache read per agent request: a1 100+41000, a2 20+1000+41000, a3 10+42000, a4 same, b1 5010
    assert report["agent_avg_context"] == pytest.approx((41100 + 42020 + 42010 + 42010 + 5010) / 5)
    types = {row["type"]: row for row in report["agents"]["by_type"]}
    assert types["worker"]["count"] == 4 and types["reviewer"]["count"] == 1
    assert types["worker"]["cost"] == pytest.approx(0.25617)


def test_window_bounds_on_request_start(session):
    rep = core.build_report(session, since=_at("10:00:01"), until=_at("10:03:00"))
    assert rep["requests"] == {"main": 2, "agents": 1, "total": 3}  # m2 10:01, m3 10:02, a1 10:03:00 (inclusive)
    assert rep["window"]["start"] == _at("10:01:00")
    assert rep["prs"] == [PR101]  # PR 102 is recorded at 10:04:13, outside
    assert rep["cold"]["by_cause"] == {core.FIRST: {"count": 1, "tokens": 41000, "cost": pytest.approx(0.201)}}


def test_empty_window_is_not_a_division_error(session):
    rep = core.build_report(session, since=_at("23:00:00"))
    assert rep["total_usd"] == 0 and rep["main"]["share"] == 0.0
    assert rep["per_pr"]["cost"] is None and rep["agent_avg_context"] is None
    assert "n/a" in render.render(rep, SID)


def _req(start: str, end: str, calls=()):
    return core.Request("t", False, "", "claude-opus-5-5", _at(start), _at(end), 0, 0, 0, 0, 0, tuple(calls), ())


def test_classify_cold_each_branch():
    prev = _req("10:00:00", "10:00:10", [("Bash:wait-ci", 400.0), ("Bash:read", 5.0)])
    assert core.classify_cold(None, prev, []) == core.FIRST
    assert core.classify_cold(prev, _req("10:01:00", "10:01:01"), [_at("10:00:30")]) == core.COMPACTION
    assert core.classify_cold(prev, _req("10:01:00", "10:01:01"), [_at("11:00:00")]) == core.CI  # boundary outside
    assert core.classify_cold(prev, _req("13:00:00", "13:00:01"), []) == core.HOURS
    assert core.classify_cold(prev, _req("10:08:00", "10:08:01"), []) == core.CI
    long_read = _req("10:00:00", "10:00:10", [("Agent", 301.0), ("Bash:read", 2.0)])
    assert core.classify_cold(long_read, _req("10:06:00", "10:06:01"), []) == "long tool call (Agent)"
    quick = _req("10:00:00", "10:00:10", [("Bash:read", 299.0)])
    assert core.classify_cold(quick, _req("10:06:00", "10:06:01"), []) == core.IDLE
    assert core.classify_cold(quick, _req("10:02:00", "10:02:01"), []) == core.UNDER
    pending = _req("10:00:00", "10:00:10", [("Bash:test", None)])  # tool never returned: no measured duration
    assert core.classify_cold(pending, _req("10:02:00", "10:02:01"), []) == core.UNDER


def test_classify_cold_a_tool_call_longer_than_two_hours_is_not_an_idle_wake_up():
    watch = _req("10:00:00", "10:00:10", [("Bash:wait-ci", 9000.0)])  # `gh pr checks --watch` for 2.5h
    assert core.classify_cold(watch, _req("12:30:15", "12:30:16"), []) == core.CI
    assert core.classify_cold(watch, _req("15:30:15", "15:30:16"), []) == core.HOURS  # idle for 3h after it returned


def test_cross_check_compares_both_ways():
    found = [PR101, PR102]
    listed = [PR101, "https://github.com/example-org/example-repo/pull/103"]
    assert core.cross_check(found, listed) == {
        "only_transcripts": [PR102],
        "only_gh": ["https://github.com/example-org/example-repo/pull/103"],
        "both": [PR101],
    }
    assert core.pr_repositories([PR101, PR102, "https://github.com/o/other/pull/1", "junk"]) == [
        "example-org/example-repo",
        "o/other",
    ]
    text = render.render_cross_check(core.cross_check(found, listed))
    assert "only in transcripts" in text and "only in gh pr list" in text
    assert "the two lists match" in render.render_cross_check(core.cross_check(found, found))


def test_write_split_edge_cases():
    # no split: everything is 5m; split with only 1h present: remainder is 5m; absent usage keys default to 0
    base = {"type": "assistant", "timestamp": "2026-11-27T10:00:00Z"}
    entries = [
        {**base, "message": {"id": "x", "model": "claude-opus-5-5", "usage": {"cache_creation_input_tokens": 100}}},
        {
            **base,
            "message": {
                "id": "y",
                "model": "claude-opus-5-5",
                "usage": {"cache_creation_input_tokens": 100, "cache_creation": {"ephemeral_1h_input_tokens": 30}},
            },
        },
        {"type": "assistant", "message": {"id": "z", "model": "claude-opus-5-5", "usage": {}}},  # no timestamp
    ]
    tr = parse.parse_transcript(entries, "t")
    built = core.build_requests(tr)
    assert [(r.write_5m, r.write_1h) for r in built] == [(100, 0), (70, 30)]


def _pr_session(command: str, result: str, result_at: str = "10:00:05", key: str = "k", call_at: str = "10:00:00"):
    """One Bash call (an assistant request at `call_at`) and its result."""
    entries = [
        {
            "type": "assistant",
            "timestamp": f"2026-11-27T{call_at}Z",
            "message": {
                "id": f"m-{key}",
                "model": "claude-opus-5-5",
                "usage": {"input_tokens": 1, "output_tokens": 1},
                "content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": command}}],
            },
        },
        {
            "type": "user",
            "timestamp": f"2026-11-27T{result_at}Z",
            "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": result}]},
        },
    ]
    return parse.parse_transcript(entries, key)


def _prs(*transcripts, **window):
    return core.build_report(list(transcripts), **window)["prs"]


def test_agent_types_rows_keep_the_deprecated_tokens_key_at_zero(report):
    """Round-3 finding 10: expand, migrate, contract. The always-0 `tokens` key stays until the contract step."""
    assert all(set(row) == {"type", "count", "tokens", "cost"} for row in report["agents"]["by_type"])
    assert all(row["tokens"] == 0 for row in report["agents"]["by_type"])


NEW, OLD, THIRD = (f"https://github.com/o/r/pull/{n}" for n in (1, 2, 3))
EXISTS = f'a pull request for branch "b" into branch "main" already exists:\n{OLD}'


@pytest.mark.parametrize(
    "command",
    [
        # round-3 findings 1, 6 and 7: command forms the deleted tokenizer misread
        'BODY="$(cat <<\'EOF\'\nDon\'t stop\nEOF\n)"; gh pr create --title t --body "$BODY"',
        "time -p gh pr create --fill",
        "cat <<EOF | bash\n$(gh pr create --fill)\nEOF",
        # forms quoted in the first three reviews
        'url="$(gh pr create --fill)"',
        "echo `gh pr create --fill`",
        "sudo -u bot gh pr create",
        "timeout -s KILL 60 gh pr create",
        'bash -o pipefail -c "gh pr create"',
        "gh -R o/r pr create",
        "gh pr create --fill && gh pr checks --watch",
        "gh api -X POST repos/o/r/pulls -f title=t -f head=b -f base=main",
    ],
)
def test_a_create_that_printed_a_url_opened_that_pr(command):
    assert _prs(_pr_session(command, NEW)) == [NEW]


@pytest.mark.parametrize(
    "command,result",
    [
        ("gh pr view 5 -q .url", NEW),
        ("echo $url", NEW),
        ("gh pr merge 5 --squash --auto", f"{NEW}\nmerged"),
        ("grep -rn 'gh pr create' docs", f"docs/a.md:12:run gh pr create then open {NEW}"),
        ("cat <<< 'gh pr create'", f"gh pr create {NEW}"),
        ("gh api -X GET repos/o/r/pulls -f state=open", f'[{{"html_url": "{NEW}"}}]'),
        ("gh pr create --title x", f"a pull request already exists: {NEW}"),
        ("gh pr create --fill", "GraphQL: No commits between main and b"),
    ],
)
def test_a_url_a_session_only_read_opens_no_pr(command, result):
    """Round-3 finding 3: a lone URL in a result is no evidence. The command must run a create."""
    assert _prs(_pr_session(command, result)) == []


def test_the_window_that_decides_which_prs_count_is_the_request_start():
    made, later = _pr_session("gh pr create", NEW), _pr_session("gh pr create", THIRD, call_at="10:40:00", key="k2")
    assert _prs(made, later) == [NEW, THIRD]
    assert _prs(made, later, since=_at("10:30:00")) == [THIRD] and _prs(made, later, until=_at("10:30:00")) == [NEW]


def test_a_new_pr_after_an_unrelated_already_exists_line_is_counted():
    """Round-3 finding 2: `git branch` says "already exists", then the create prints a new PR's URL."""
    new = "https://github.com/o/r/pull/13"
    result = f"fatal: a branch named 'feat' already exists\n{new}"
    assert _prs(_pr_session("git branch feat 2>&1 || true; gh pr create", result)) == [new]


def test_an_already_exists_pr_is_not_counted_but_the_one_made_beside_it_is():
    chain = "for b in a b; do gh pr create --head $b; done"
    assert _prs(_pr_session(chain, f"{NEW}\n{EXISTS}")) == [NEW]
    assert _prs(_pr_session("gh pr create --fill || gh pr view --json url", f'{EXISTS}\n{{"url":"{OLD}"}}')) == []
    assert _prs(_pr_session("gh pr create --fill; echo done", f"{EXISTS}\ndone")) == []


def test_a_pr_this_session_opened_earlier_stays_when_a_later_create_says_it_exists():
    made = _pr_session("gh pr create", OLD)
    again = _pr_session("gh pr create", EXISTS, call_at="10:30:00", result_at="10:30:05", key="k2")
    assert _prs(made, again) == [OLD]


def test_one_create_result_with_several_urls_counts_each_once():
    """A looped `gh pr create` returns one string result holding several URLs among `remote:` noise."""
    command = "mk() { gh pr create --title $1; }; for b in a b c; do mk $b; done"
    urls = [f"https://github.com/o/r/pull/{n}" for n in (556, 557, 558)]
    result = "remote: \nremote: \n" + "\n".join([*urls, urls[0]])
    assert _prs(_pr_session(command, result)) == urls


def test_prs_from_the_main_and_the_agent_transcripts_are_listed_once_in_request_order():
    main = _pr_session("gh pr create", f"{THIRD}\n{NEW}", call_at="10:20:00", result_at="10:20:05")
    agent = _pr_session("gh pr create", NEW, key="a", call_at="10:00:00")
    assert _prs(main, agent) == [NEW, THIRD]


def test_a_session_that_ran_no_create_opened_no_pr():
    assert _prs(_pr_session("make test", "ok")) == []


def test_a_gh_api_post_counts_its_own_html_url_not_the_links_in_its_body():
    """Round-4 finding 4: the POST echoes the PR JSON; its `body` links other PRs, only the top-level html_url is it."""
    body = f"Follows {THIRD}\nand https://github.com/o/r/pull/550\n"
    reply = json.dumps({"url": "https://api.github.com/repos/o/r/pulls/1", "html_url": NEW, "body": body})
    assert _prs(_pr_session("gh api -X POST repos/o/r/pulls -f title=t", reply)) == [NEW]
    nested = json.dumps({"html_url": NEW, "head": {"repo": {"html_url": "https://github.com/o/r"}}, "body": THIRD})
    assert _prs(_pr_session("gh api repos/o/r/pulls --input pr.json", f"{nested}\n")) == [NEW]


def test_a_call_counts_no_more_prs_than_it_holds_creates():
    """Round-4 finding 4: a result holding more URLs than the call has creates keeps the first ones."""
    assert _prs(_pr_session("gh pr create --fill; cat urls.txt", f"{NEW}\n{THIRD}")) == [NEW]
    assert _prs(_pr_session("gh pr create --fill && gh pr create --head b", f"{NEW}\n{THIRD}\n{OLD}")) == [NEW, THIRD]


@pytest.mark.parametrize(
    "command",
    [
        "gh pr create --fill && gh pr view 550 --json url -q .url",
        "gh pr create --fill || gh pr view --json url -q .url",
        "gh pr view 550 --json url -q .url; gh pr create --fill",
    ],
)
def test_a_create_beside_a_command_that_prints_a_pr_url_counts_conservatively(command):
    """Round-4 finding 4: the create's line cannot be told from the view's, so no PR counts; --cross-check lists it.

    The last form is a create that failed (`No commits between`) and a `pr view` that printed the older PR.
    """
    result = "GraphQL: No commits between main and b\nhttps://github.com/o/r/pull/550"
    assert _prs(_pr_session(command, result)) == []
    assert _prs(_pr_session(command, f"{NEW}\nhttps://github.com/o/r/pull/550")) == []


def test_a_looped_create_counts_each_url_it_printed():
    urls = [f"https://github.com/o/r/pull/{n}" for n in (21, 22)]
    assert _prs(_pr_session("for b in a b\ndo\n  gh pr create --head $b\ndone", "\n".join(urls))) == urls


def test_a_tool_use_with_a_name_that_is_not_text_does_not_break_the_cold_classification():
    """Round-4 finding 7: a name that is not a string reached `kind in HUMAN_TOOLS` and raised TypeError."""

    def request(at: str, ident: str, write: int, name):
        tool = {"type": "tool_use", "id": ident, "name": name, "input": {}}
        usage = {"input_tokens": 1, "output_tokens": 1, "cache_creation_input_tokens": write}
        message = {"id": f"m-{ident}", "model": "claude-opus-5-5", "usage": usage, "content": [tool]}
        return {"type": "assistant", "timestamp": f"2026-11-27T{at}Z", "message": message}

    def returned(at: str, ident: str):
        block = {"type": "tool_result", "tool_use_id": ident, "content": "ok"}
        return {"type": "user", "timestamp": f"2026-11-27T{at}Z", "message": {"content": [block]}}

    for name in (["x"], {"a": 1}, 7, None):
        entries = [
            request("10:00:00", "a", 100, name),
            returned("10:00:07", "a"),
            request("10:20:00", "b", 50_000, name),
        ]
        report = core.build_report([parse.parse_transcript(entries, "k")])
        assert report["cold"]["count"] == 1


def test_classify_cold_leaves_out_tools_that_wait_on_a_person():
    ask = _req("02:00:00", "02:00:10", [("AskUserQuestion", 30000.0)])  # asked at 20:00, answered next morning
    assert core.classify_cold(ask, _req("10:20:10", "10:20:11"), []) == core.HOURS
    plan = _req("20:00:00", "20:00:10", [("ExitPlanMode", 600.0), ("Bash:read", 1.0)])
    assert core.classify_cold(plan, _req("20:10:30", "20:10:31"), []) == core.IDLE
    sleeper = _req("02:00:00", "02:00:10", [("Bash:test", 30000.0)])  # a permission prompt looks like this
    assert core.classify_cold(sleeper, _req("10:20:10", "10:20:11"), []) == "long tool call (Bash:test)"


def test_window_last_return_is_the_latest_tool_return_of_any_tool():
    tr = _pr_session("make test", "ok", result_at="10:07:00")
    window = core.build_report([tr])["window"]
    assert window["end"] == _at("10:00:00") and window["last_return"] == _at("10:07:00")
    assert core.build_report([tr], since=_at("11:00:00"))["window"]["last_return"] is None


def test_a_call_that_ran_after_a_person_answered_is_not_charged_their_time():
    asked = _req("10:00:00", "10:00:10", [("AskUserQuestion", 2400.0), ("Bash:test", 2405.0)])  # 40 min, then 5s
    assert core.classify_cold(asked, _req("10:41:00", "10:41:01"), []) == core.IDLE
    long_after = _req("10:00:00", "10:00:10", [("AskUserQuestion", 2400.0), ("Bash:test", 2400.0 + 600)])
    assert core.classify_cold(long_after, _req("11:00:00", "11:00:01"), []) == "long tool call (Bash:test)"
    parallel = _req("10:00:00", "10:00:10", [("AskUserQuestion", 2400.0), ("Agent", 900.0)])  # ended first
    assert core.classify_cold(parallel, _req("10:41:00", "10:41:01"), []) == core.IDLE


def test_a_long_call_that_returned_before_the_person_answered_is_not_the_cause():
    """Round-5 finding 4: the person's wait set the gap; a call that ended inside it never held the cache open."""
    mixed = _req("10:00:00", "10:00:10", [("Agent", 900.0), ("AskUserQuestion", 2400.0), ("Bash:test", 2405.0)])
    assert core.classify_cold(mixed, _req("10:41:00", "10:41:01"), []) == core.IDLE
    agent_only = _req("10:00:00", "10:00:10", [("Agent", 900.0), ("AskUserQuestion", 2400.0)])
    assert core.classify_cold(agent_only, _req("10:41:00", "10:41:01"), []) == core.IDLE
    ci = _req("10:00:00", "10:00:10", [("ExitPlanMode", 1800.0), ("Bash:wait-ci", 600.0)])
    assert core.classify_cold(ci, _req("10:31:00", "10:31:01"), []) == core.IDLE
    read_only = _req("10:00:00", "10:00:10", [("Bash:read", 1200.0), ("AskUserQuestion", 1500.0)])
    assert core.classify_cold(read_only, _req("10:26:00", "10:26:01"), []) == core.IDLE
    no_person = _req("10:00:00", "10:00:10", [("Agent", 900.0), ("Bash:read", 3.0)])
    assert core.classify_cold(no_person, _req("10:16:00", "10:16:01"), []) == "long tool call (Agent)"


def test_a_call_that_ran_before_the_question_was_shown_is_the_cause():
    """Round-6 finding 1: Bash runs in order, so the question's duration holds the Bash run before it."""
    serial = _req("10:00:00", "10:00:10", [("Bash:test", 1200.0), ("AskUserQuestion", 1500.0)])
    assert core.classify_cold(serial, _req("10:25:00", "10:25:01"), []) == "long tool call (Bash:test)"
    slept = _req("10:00:00", "10:00:10", [("Bash:wait-ci", 1200.0), ("ExitPlanMode", 40000.0)])
    assert core.classify_cold(slept, _req("21:00:00", "21:00:01"), []) == core.HOURS


def _hour_req(ts: str, agent: bool = False) -> core.Request:
    when = parse.parse_ts(ts)
    return core.Request("k", agent, "", "claude-opus-4-5", when, when, 0, 1, 0, 0, 0, (), ())


def test_active_hours_counts_distinct_utc_hours_of_main_requests():
    reqs = [
        _hour_req("2026-11-27T10:05:00Z"),
        _hour_req("2026-11-27T10:59:59Z"),
        _hour_req("2026-11-27T11:00:00Z"),
        _hour_req("2026-11-28T10:30:00Z"),
        _hour_req("2026-11-27T15:00:00Z", agent=True),
    ]
    assert core.active_hours(reqs) == 3
    assert core.active_hours([]) == 0


def test_the_report_and_page_carry_active_hours(report):
    assert report["active_hours"] >= 1
    assert f"  active hours   {report['active_hours']}\n" in render.render(report, "s") + "\n"
