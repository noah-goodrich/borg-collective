"""The CLI end to end over the fixture projects dir."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from borg_core.gh.shell import GhError
from borg_core.spend import cli, shell

PROJECTS = str(Path(__file__).parent / "fixtures" / "projects")


def _run(capsys, *argv):
    code = cli.main(["--projects-dir", PROJECTS, *argv])
    captured = capsys.readouterr()
    return code, captured.out, captured.err


def test_human_page(capsys):
    code, out, _ = _run(capsys, "--session", "11111111")
    assert code == 0
    assert "total          $2.51  (17 requests)" in out
    assert "PRs opened     2" in out and "window         2026-11-27T10:00:00Z .. 2026-11-27T13:21:00Z" in out


def test_json_has_window_strings_and_session(capsys):
    code, out, _ = _run(capsys, "--session", "11111111", "--json", "--until", "2026-11-27T10:03:00Z")
    doc = json.loads(out)
    assert code == 0 and doc["requests"]["total"] == 4 and doc["cross_check"] is None
    assert doc["window"] == {
        "start": "2026-11-27T10:00:00Z",
        "end": "2026-11-27T10:03:00Z",
        "last_return": "2026-11-27T10:03:00Z",
    }
    assert doc["session"].startswith("11111111-aaaa")


def test_cross_check_uses_window_and_prints_difference(capsys, monkeypatch):
    seen = {}

    def fake(prs, start, end):
        seen.update(prs=prs, start=start, end=end)
        urls = [
            "https://github.com/example-org/example-repo/pull/101",
            "https://github.com/example-org/example-repo/pull/7",
        ]
        return urls, ["example-org/example-repo"], []

    monkeypatch.setattr(shell, "listed_prs", fake)
    code, out, _ = _run(capsys, "--session", "11111111", "--cross-check")
    assert code == 0 and seen["start"] == "2026-11-27T09:55:00Z" and seen["end"] == "2026-11-27T13:26:00Z"
    assert "only in transcripts: https://github.com/example-org/example-repo/pull/102" in out
    assert "only in gh pr list:  https://github.com/example-org/example-repo/pull/7" in out
    code, out, _ = _run(capsys, "--session", "11111111", "--cross-check", "--json")
    assert json.loads(out)["cross_check"]["only_gh"] == ["https://github.com/example-org/example-repo/pull/7"]


@pytest.mark.parametrize(
    "argv,message",
    [
        (["--session", "nope"], "no session matches 'nope'"),
        (["--session", "11111111", "--since", "yesterday"], "--since is not an ISO-8601 time"),
    ],
)
def test_errors_are_named_and_exit_2(capsys, argv, message):
    code, _, err = _run(capsys, *argv)
    assert code == 2 and message in err


def test_usage_error_exits_2_and_help_exits_0(capsys):
    assert cli.main([]) == 2
    assert cli.main(["--help"]) == 0
    capsys.readouterr()


def test_default_projects_dir_from_env(capsys, monkeypatch, tmp_path):
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path))
    assert cli.main(["--session", "11111111"]) == 2
    assert "no session matches" in capsys.readouterr().err


def test_cross_check_says_which_repositories_it_covers(capsys, monkeypatch):
    monkeypatch.setattr(shell, "listed_prs", lambda prs, start, end: ([], ["o/r"], ["o/r"]))
    _, out, _ = _run(capsys, "--session", "11111111", "--cross-check")
    assert "checked only in: o/r (PRs in other repositories are not checked)" in out
    assert "list hit the limit in o/r" in out


def _session_dir(tmp_path, lines):
    proj = tmp_path / "-r"
    proj.mkdir()
    (proj / "22222222-aaaa.jsonl").write_text("\n".join(lines) + "\n")
    return str(tmp_path)


def _create_pr_lines(result_at):
    use = {
        "type": "assistant",
        "timestamp": "2026-11-27T10:00:00Z",
        "message": {
            "id": "m1",
            "model": "claude-opus-5-5",
            "usage": {"input_tokens": 1, "output_tokens": 1},
            "content": [{"type": "tool_use", "id": "t1", "name": "Bash", "input": {"command": "gh pr create"}}],
        },
    }
    done = {
        "type": "user",
        "timestamp": result_at,
        "message": {
            "content": [{"type": "tool_result", "tool_use_id": "t1", "content": "https://github.com/o/r/pull/3"}]
        },
    }
    link = {"type": "pr-link", "timestamp": result_at, "prUrl": "https://github.com/o/r/pull/3"}
    return [json.dumps(use), json.dumps(done), json.dumps(link)]


def test_cross_check_window_reaches_a_pr_tool_that_returns_after_the_last_request(capsys, monkeypatch, tmp_path):
    seen = {}

    def fake(prs, start, end):
        seen.update(start=start, end=end)
        return [], ["o/r"], []

    monkeypatch.setattr(shell, "listed_prs", fake)
    projects = _session_dir(tmp_path, _create_pr_lines("2026-11-27T10:07:00Z"))
    assert cli.main(["--projects-dir", projects, "--session", "22222222", "--cross-check"]) == 0
    capsys.readouterr()
    assert seen == {"start": "2026-11-27T09:55:00Z", "end": "2026-11-27T10:12:00Z"}


def test_unexpected_failures_exit_2_with_a_name_not_a_traceback(capsys, monkeypatch, tmp_path):
    def boom(exc):
        def raiser(*_args):
            raise exc

        return raiser

    for exc in (GhError("gh pr list timed out"), json.JSONDecodeError("bad", "x", 0)):
        monkeypatch.setattr(shell, "listed_prs", boom(exc))
        code, _, err = _run(capsys, "--session", "11111111", "--cross-check")
        assert code == 2 and err.startswith("borg spend: ") and "Traceback" not in err
    bad_ts = {"type": "user", "timestamp": "not a time", "message": {"content": [{"type": "tool_result", "tool_use_id": "x"}]}}
    projects = _session_dir(tmp_path, [json.dumps(bad_ts)])
    assert cli.main(["--projects-dir", projects, "--session", "22222222"]) == 2
    assert "borg spend: " in capsys.readouterr().err


def test_cross_check_window_ends_at_the_last_tool_return_of_any_tool(capsys, monkeypatch, tmp_path):
    """A PR opened by a command the report does not recognise is still inside the window: any tool return extends it."""
    seen = {}
    monkeypatch.setattr(shell, "listed_prs", lambda prs, start, end: seen.update(end=end) or ([], [], []))
    lines = _create_pr_lines("2026-11-27T10:07:00Z")
    lines[0] = lines[0].replace("gh pr create", "make test")
    projects = _session_dir(tmp_path, lines)
    assert cli.main(["--projects-dir", projects, "--session", "22222222", "--cross-check"]) == 0
    capsys.readouterr()
    assert seen == {"end": "2026-11-27T10:12:00Z"}


@pytest.mark.parametrize(
    "bad",
    [
        {"type": "assistant", "timestamp": 12345, "message": {"id": "a", "model": "m", "usage": {}}},
        {"type": "assistant", "timestamp": "2026-11-27T10:00:00Z", "message": {"id": "a", "model": "m", "usage": []}},
        {"type": "user", "timestamp": ["x"], "isCompactSummary": True, "message": {"content": []}},
        {
            "type": "assistant",
            "timestamp": "2026-11-27T10:00:00Z",
            "message": {"model": "m", "usage": {"output_tokens": "9"}},
        },
    ],
)
def test_malformed_entries_exit_2_with_a_message_not_a_traceback(capsys, tmp_path, bad):
    projects = _session_dir(tmp_path, ["[]", '"x"', json.dumps(bad)])
    assert cli.main(["--projects-dir", projects, "--session", "22222222"]) == 2
    err = capsys.readouterr().err
    assert err.startswith("borg spend: ") and "Traceback" not in err


def test_lines_that_are_not_objects_are_skipped(capsys, tmp_path):
    projects = _session_dir(tmp_path, ["[]", '"x"', "5", "null", *_create_pr_lines("2026-11-27T10:00:05Z")])
    assert cli.main(["--projects-dir", projects, "--session", "22222222"]) == 0
    assert "PRs opened     1" in capsys.readouterr().out


def test_cross_check_window_has_slack_for_clock_skew_at_both_ends(capsys, monkeypatch, tmp_path):
    """GitHub stamps `created_at` by its own clock: a PR 2s after the last tool return is still in the window."""
    seen = {}
    monkeypatch.setattr(shell, "listed_prs", lambda prs, start, end: seen.update(start=start, end=end) or ([], [], []))
    projects = _session_dir(tmp_path, _create_pr_lines("2026-11-27T10:00:05Z"))
    assert cli.main(["--projects-dir", projects, "--session", "22222222", "--cross-check"]) == 0
    capsys.readouterr()
    created_before, created_after = "2026-11-27T09:59:00Z", "2026-11-27T10:00:07Z"
    assert seen["start"] <= created_before and seen["end"] >= created_after
    assert seen["start"] == "2026-11-27T09:55:00Z" and seen["end"] == "2026-11-27T10:05:05Z"


def test_a_programming_error_is_not_reported_as_an_input_error(monkeypatch):
    monkeypatch.setattr(shell, "listed_prs", lambda *_args: (_ for _ in ()).throw(ValueError("a bug")))
    with pytest.raises(ValueError, match="a bug"):
        cli.main(["--projects-dir", PROJECTS, "--session", "11111111", "--cross-check"])


def test_an_unreadable_transcript_exits_2_by_name(capsys, tmp_path):
    projects = _session_dir(tmp_path, ["{}"])
    transcript = next(Path(projects).glob("*/22222222*.jsonl"))
    transcript.chmod(0)
    try:
        assert cli.main(["--projects-dir", projects, "--session", "22222222"]) == 2
    finally:
        transcript.chmod(0o600)
    err = capsys.readouterr().err
    assert err.startswith("borg spend: cannot read transcript ") and "Traceback" not in err


@pytest.mark.parametrize("rows", ['[null]', '[1, "x"]', '{"url": "u"}', '"x"', "5"])
def test_gh_rows_that_are_not_objects_exit_2_by_name(capsys, monkeypatch, rows):
    monkeypatch.setattr(shell.gh, "run", lambda argv: (0, rows, ""))
    code, _, err = _run(capsys, "--session", "11111111", "--cross-check")
    assert code == 2 and err.startswith("borg spend: gh pr list for ") and "Traceback" not in err
