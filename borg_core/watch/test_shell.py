"""Oracles for the watcher's impure rungs, run against a stub `gh` and throwaway git repositories."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from borg_core import paths
from borg_core.watch import shell
from borg_core.watch.conftest import git_in, head_sha

PR_NODE = {
    "number": 7,
    "title": "Add thing",
    "state": "OPEN",
    "reviewDecision": "APPROVED",
    "author": {"login": "alice"},
    "headRefOid": "a" * 40,
    "comments": {"totalCount": 3},
}
ISSUE_NODE = {"number": 12, "title": "Idea", "author": {"login": "bob"}, "comments": {"totalCount": 2}}


def _payload(prs=None, issues=None) -> str:
    repo = {"pullRequests": {"nodes": prs if prs is not None else [PR_NODE]}}
    if issues is not None:
        repo["issues"] = {"nodes": issues}
    return json.dumps({"data": {"repository": repo}})


# ── snapshot persistence ────────────────────────────────────────────────────────────────────────


def test_snapshot_lives_in_the_state_root(gh, tmp_path):
    assert shell.snapshot_path() == tmp_path / "state" / "borg" / "pr-watch-snapshot.json"


def test_save_then_load_round_trips_and_leaves_no_temp_file(gh):
    snap = {"prs": [{"number": 1, "head": "abc"}], "issues": []}
    shell.save_snapshot(snap)
    assert shell.load_snapshot() == snap
    assert [p.name for p in shell.snapshot_path().parent.iterdir()] == [shell.SNAPSHOT_NAME]


def test_save_creates_the_missing_state_directory(gh, tmp_path):
    assert not (tmp_path / "state").exists()
    shell.save_snapshot({"prs": []})
    assert shell.snapshot_path().is_file()


def test_save_replaces_an_earlier_snapshot_whole(gh):
    shell.save_snapshot({"prs": [{"number": 1}], "extra": True})
    shell.save_snapshot({"prs": [{"number": 2}]})
    assert shell.load_snapshot() == {"prs": [{"number": 2}]}


def test_a_missing_snapshot_loads_as_empty(gh):
    assert shell.load_snapshot() == {}


@pytest.mark.parametrize("text", ["{not json", "", "[1, 2]", '"a string"', "null"])
def test_an_unreadable_or_non_object_snapshot_loads_as_empty(gh, text):
    path = shell.snapshot_path()
    path.parent.mkdir(parents=True)
    path.write_text(text, encoding="utf-8")
    assert shell.load_snapshot() == {}


def test_a_snapshot_in_the_old_config_dir_is_still_read(gh):
    old = paths.borg_dir() / shell.SNAPSHOT_NAME
    old.parent.mkdir(parents=True)
    old.write_text(json.dumps({"prs": [{"number": 9}]}), encoding="utf-8")
    assert shell.load_snapshot() == {"prs": [{"number": 9}]}


def test_the_state_root_copy_wins_over_the_old_config_dir_copy(gh):
    old = paths.borg_dir() / shell.SNAPSHOT_NAME
    old.parent.mkdir(parents=True)
    old.write_text(json.dumps({"prs": [{"number": 9}]}), encoding="utf-8")
    shell.save_snapshot({"prs": [{"number": 1}]})
    assert shell.load_snapshot() == {"prs": [{"number": 1}]}


# ── sweep ───────────────────────────────────────────────────────────────────────────────────────


def test_sweep_maps_prs_and_issues_to_flat_records(gh):
    gh.respond("graphql", _payload(issues=[ISSUE_NODE]))
    assert shell.sweep("o", "r") == {
        "prs": [
            {
                "number": 7,
                "title": "Add thing",
                "state": "OPEN",
                "review_decision": "APPROVED",
                "author": "alice",
                "head": "a" * 40,
                "comment_count": 3,
            }
        ],
        "issues": [{"number": 12, "title": "Idea", "author": "bob", "comment_count": 2}],
    }


def test_sweep_passes_owner_and_name_as_typed_fields_in_one_call(gh):
    gh.respond("graphql", _payload())
    shell.sweep("acme", "widgets")
    (argv,) = gh.calls()
    assert argv[:3] == ["api", "graphql", "-f"]
    assert argv[3].startswith("query=") and "pullRequests" in argv[3] and "issues" in argv[3]
    assert argv[4:] == ["-F", "owner=acme", "-F", "name=widgets"]


def test_sweep_parses_a_partial_success_that_exits_nonzero(gh):
    gh.respond("graphql", _payload(), rc=1)
    assert [p["number"] for p in shell.sweep("o", "r")["prs"]] == [7]


def test_sweep_defaults_every_missing_field(gh):
    gh.respond("graphql", _payload(prs=[{"number": 3}], issues=[{"number": 4}]))
    assert shell.sweep("o", "r") == {
        "prs": [
            {"number": 3, "title": "", "state": "", "review_decision": "", "author": "", "head": "", "comment_count": 0}
        ],
        "issues": [{"number": 4, "title": "", "author": "", "comment_count": 0}],
    }


def test_sweep_treats_null_author_and_comments_as_empty(gh):
    node = {"number": 5, "author": None, "comments": None}
    gh.respond("graphql", _payload(prs=[node], issues=[node]))
    out = shell.sweep("o", "r")
    assert out["prs"][0]["author"] == "" and out["prs"][0]["comment_count"] == 0
    assert out["issues"][0]["author"] == "" and out["issues"][0]["comment_count"] == 0


def test_sweep_skips_non_object_nodes(gh):
    gh.respond("graphql", _payload(prs=[None, "x", PR_NODE], issues=[None, 3, ISSUE_NODE]))
    out = shell.sweep("o", "r")
    assert [p["number"] for p in out["prs"]] == [7]
    assert [i["number"] for i in out["issues"]] == [12]


def test_sweep_without_an_issues_block_reports_no_issues(gh):
    gh.respond("graphql", _payload())
    assert shell.sweep("o", "r")["issues"] == []


def test_sweep_with_an_empty_pr_list_is_a_real_result_not_a_failure(gh):
    gh.respond("graphql", _payload(prs=[]))
    assert shell.sweep("o", "r") == {"prs": [], "issues": []}


@pytest.mark.parametrize(
    "out",
    [
        "",
        "not json",
        "{}",
        '{"errors": [{"message": "boom"}]}',
        '{"data": null}',
        '{"data": {"repository": null}}',
        '{"data": {"repository": {"pullRequests": null}}}',
    ],
)
def test_sweep_returns_empty_when_there_is_no_usable_data_block(gh, out):
    gh.respond("graphql", out, rc=1)
    assert shell.sweep("o", "r") == {}


def test_sweep_returns_empty_when_gh_is_not_installed(gh, monkeypatch):
    monkeypatch.setenv("PATH", str(Path(gh.root) / "nowhere"))
    assert shell.sweep("o", "r") == {}


def test_sweep_returns_empty_when_gh_times_out(gh):
    gh.hang("graphql")
    assert shell.sweep("o", "r", timeout=1) == {}


# ── trees_identical ─────────────────────────────────────────────────────────────────────────────


def test_an_amended_message_leaves_the_tree_identical(clone):
    old = head_sha(clone)
    git_in(clone, "commit", "-q", "--amend", "-m", "reworded")
    new = head_sha(clone)
    assert old != new
    assert shell.trees_identical(str(clone), old, new) is True


def test_a_content_change_is_not_identical(clone):
    old = head_sha(clone)
    (clone / "f.txt").write_text("two\n", encoding="utf-8")
    git_in(clone, "commit", "-q", "-am", "edit")
    assert shell.trees_identical(str(clone), old, head_sha(clone)) is False


def test_same_commit_is_refused_even_though_git_would_say_identical(clone):
    sha = head_sha(clone)
    assert shell.trees_identical(str(clone), sha, sha) is False


@pytest.mark.parametrize("old,new", [("", "abc"), ("abc", "")])
def test_a_missing_sha_is_refused(clone, old, new):
    assert shell.trees_identical(str(clone), old, new) is False


def test_an_unknown_sha_is_refused(clone):
    assert shell.trees_identical(str(clone), head_sha(clone), "f" * 40) is False


def test_a_directory_that_is_not_a_repository_is_refused(tmp_path):
    assert shell.trees_identical(str(tmp_path), "a" * 40, "b" * 40) is False


def test_no_git_binary_is_refused(clone, monkeypatch, tmp_path):
    old = head_sha(clone)
    git_in(clone, "commit", "-q", "--amend", "-m", "reworded")
    new = head_sha(clone)
    monkeypatch.setenv("PATH", str(tmp_path / "nowhere"))
    assert shell.trees_identical(str(clone), old, new) is False


# ── comments ────────────────────────────────────────────────────────────────────────────────────


def test_comments_returns_association_and_body_only(gh):
    gh.respond(
        "comments",
        json.dumps(
            {
                "comments": [
                    {"authorAssociation": "OWNER", "body": "hi", "author": {"login": "x"}},
                    {"authorAssociation": None, "body": None},
                    "junk",
                ]
            }
        ),
    )
    assert shell.comments("o/r", 7) == [
        {"author_association": "OWNER", "body": "hi"},
        {"author_association": "", "body": ""},
    ]
    assert gh.calls() == [["pr", "view", "7", "--repo", "o/r", "--json", "comments"]]


@pytest.mark.parametrize("out", ["", "{}", '{"comments": null}', "garbage"])
def test_comments_is_empty_for_empty_or_garbled_output(gh, out):
    gh.respond("comments", out)
    assert shell.comments("o/r", 7) == []


def test_comments_is_empty_when_gh_is_not_installed(gh, monkeypatch, tmp_path):
    monkeypatch.setenv("PATH", str(tmp_path / "nowhere"))
    assert shell.comments("o/r", 7) == []


def test_comments_is_empty_when_gh_times_out(gh):
    gh.hang("comments")
    assert shell.comments("o/r", 7, timeout=1) == []


# ── pr_state ────────────────────────────────────────────────────────────────────────────────────


@pytest.mark.parametrize("state", ["MERGED", "CLOSED", "OPEN"])
def test_pr_state_reports_the_real_state(gh, state):
    gh.respond("state", json.dumps({"state": state}))
    assert shell.pr_state("o/r", 7) == state
    assert gh.calls() == [["pr", "view", "7", "--repo", "o/r", "--json", "state"]]


@pytest.mark.parametrize("out", ["", "{}", '{"state": null}', "garbage"])
def test_pr_state_is_blank_when_it_cannot_be_determined(gh, out):
    gh.respond("state", out, rc=1)
    assert shell.pr_state("o/r", 7) == ""


def test_pr_state_is_blank_when_gh_is_not_installed(gh, monkeypatch, tmp_path):
    monkeypatch.setenv("PATH", str(tmp_path / "nowhere"))
    assert shell.pr_state("o/r", 7) == ""


def test_pr_state_is_blank_when_gh_times_out(gh):
    gh.hang("state")
    assert shell.pr_state("o/r", 7, timeout=1) == ""
