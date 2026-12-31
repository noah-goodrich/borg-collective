"""End-to-end oracles for one watcher sweep: stub `gh`, real git, real snapshot file."""

from __future__ import annotations

import json
import runpy
import sys
from pathlib import Path

import pytest

from borg_core.watch import cli, shell
from borg_core.watch.conftest import git_in, head_sha

REPO_ROOT = Path(__file__).resolve().parents[2]
OLD = "a" * 40
NEW = "b" * 40


def _pr(number=7, head=OLD, comments=0, decision=None, title="Add thing"):
    return {
        "number": number,
        "title": title,
        "state": "OPEN",
        "reviewDecision": decision,
        "author": {"login": "alice"},
        "headRefOid": head,
        "comments": {"totalCount": comments},
    }


def _graphql(*prs) -> str:
    return json.dumps({"data": {"repository": {"pullRequests": {"nodes": list(prs)}}}})


def _snap(*prs: dict) -> None:
    """Store a previous sweep. `prs` use the flat snapshot shape."""
    shell.save_snapshot({"prs": list(prs), "issues": []})


def _flat(number=7, head=OLD, comments=0, decision=""):
    return {
        "number": number,
        "title": "Add thing",
        "state": "OPEN",
        "review_decision": decision,
        "author": "alice",
        "head": head,
        "comment_count": comments,
    }


def _comment(sha: str, number=7, association="OWNER", trailer=""):
    body = f"## STACK-APPROVAL: laptop APPROVES #{number} @ {sha}{trailer}\n"
    return {"authorAssociation": association, "body": body}


def _run(*extra, repo="o/r"):
    return cli.main(["--repo", repo, *extra])


# ── argument and sweep failures ────────────────────────────────────────────────────────────────


@pytest.mark.parametrize("slug", ["noslash", "owner/", "/name", ""])
def test_a_bad_repo_slug_exits_2_and_never_calls_gh(gh, capsys, slug):
    assert _run(repo=slug) == 2
    captured = capsys.readouterr()
    assert captured.err == f"bad repo slug: {slug}\n"
    assert captured.out == ""
    assert gh.calls() == []


def test_repo_is_required(gh):
    with pytest.raises(SystemExit) as exc:
        cli.main([])
    assert exc.value.code == 2


def test_a_failed_sweep_exits_1_and_keeps_the_old_snapshot(gh, capsys):
    _snap(_flat())
    gh.respond("graphql", "", rc=1)
    assert _run() == 1
    assert "sweep returned nothing" in capsys.readouterr().err
    assert shell.load_snapshot() == {"prs": [_flat()], "issues": []}


# ── diff and report ────────────────────────────────────────────────────────────────────────────


def test_a_cold_start_is_silent_but_stores_the_snapshot(gh, capsys):
    gh.respond("graphql", _graphql(_pr()))
    assert _run() == 0
    assert capsys.readouterr().out == ""
    assert [p["number"] for p in shell.load_snapshot()["prs"]] == [7]


def test_an_unchanged_sweep_is_silent_and_makes_one_call(gh, capsys):
    _snap(_flat())
    gh.respond("graphql", _graphql(_pr()))
    assert _run() == 0
    assert capsys.readouterr().out == ""
    assert len(gh.calls()) == 1


def test_a_new_pr_and_a_new_comment_are_reported_one_line_each(gh, capsys):
    _snap(_flat(comments=1))
    gh.respond("graphql", _graphql(_pr(comments=3), _pr(number=8, head=NEW)))
    assert _run() == 0
    assert capsys.readouterr().out.splitlines() == [
        "#8 new_pr: opened by alice",
        "#7 new_comment: 2 new comment(s), now 3",
    ]


def test_the_snapshot_is_replaced_after_a_report(gh, capsys):
    _snap(_flat(comments=1))
    gh.respond("graphql", _graphql(_pr(comments=3)))
    _run()
    assert shell.load_snapshot()["prs"][0]["comment_count"] == 3


@pytest.mark.parametrize(
    "state,kind,word",
    [
        ("MERGED", "merged", "merged"),
        ("CLOSED", "closed", "closed"),
        ("OPEN", "closed", "open"),
    ],
)
def test_a_departed_pr_is_resolved_from_its_real_state(gh, capsys, state, kind, word):
    _snap(_flat(), _flat(number=9))
    gh.respond("graphql", _graphql(_pr(number=9)))
    gh.respond("state", json.dumps({"state": state}))
    assert _run() == 0
    assert capsys.readouterr().out == f"#7 {kind}: no longer open (state {word})\n"
    assert ["pr", "view", "7", "--repo", "o/r", "--json", "state"] in gh.calls()


def test_a_departed_pr_with_unknown_state_is_closed_not_merged(gh, capsys):
    _snap(_flat(), _flat(number=9))
    gh.respond("graphql", _graphql(_pr(number=9)))
    gh.respond("state", "", rc=1)
    assert _run() == 0
    assert capsys.readouterr().out == "#7 closed: no longer open (state unknown)\n"


def test_only_a_moved_head_fetches_comments(gh, capsys):
    _snap(_flat(comments=0, decision=""))
    gh.respond("graphql", _graphql(_pr(comments=1, decision="APPROVED")))
    assert _run("--apply") == 0
    assert all(call[:2] != ["pr", "view"] for call in gh.calls())
    assert gh.posted() == []


# ── allowlisted actions ────────────────────────────────────────────────────────────────────────


def test_a_moved_head_without_a_prior_stamp_posts_nothing(gh, capsys):
    _snap(_flat())
    gh.respond("graphql", _graphql(_pr(head=NEW)))
    gh.respond("comments", json.dumps({"comments": []}))
    assert _run("--apply") == 0
    assert capsys.readouterr().out == f"#7 head_moved: head {OLD[:7]} -> {NEW[:7]} (any stamp is void)\n"
    assert gh.posted() == []


def test_a_stamp_from_a_non_owner_is_ignored(gh, capsys):
    _snap(_flat())
    gh.respond("graphql", _graphql(_pr(head=NEW)))
    gh.respond("comments", json.dumps({"comments": [_comment("aaaaaaa", association="NONE")]}))
    _run("--apply")
    assert "WOULD POST" not in capsys.readouterr().out
    assert gh.posted() == []


def test_a_stamp_for_the_current_head_authorizes_nothing(gh, capsys):
    _snap(_flat())
    gh.respond("graphql", _graphql(_pr(head=NEW)))
    gh.respond("comments", json.dumps({"comments": [_comment("bbbbbbb")]}))
    _run("--apply")
    assert gh.posted() == []
    assert len(capsys.readouterr().out.splitlines()) == 1


def test_dry_run_reports_what_would_post_and_posts_nothing(gh, capsys, tmp_path):
    _snap(_flat())
    gh.respond("graphql", _graphql(_pr(head=NEW)))
    gh.respond("comments", json.dumps({"comments": [_comment("aaaaaaa")]}))
    assert _run("--repo-dir", str(tmp_path)) == 0
    lines = capsys.readouterr().out.splitlines()
    assert lines[1] == "    WOULD POST [void_notice] (re-run with --apply)"
    assert gh.posted() == []
    assert all(call[:2] != ["pr", "comment"] for call in gh.calls())


def test_apply_posts_a_void_notice_when_the_tree_changed(gh, capsys, clone):
    old = head_sha(clone)
    (clone / "f.txt").write_text("two\n", encoding="utf-8")
    git_in(clone, "commit", "-q", "-am", "edit")
    new = head_sha(clone)
    _snap(_flat(head=old))
    gh.respond("graphql", _graphql(_pr(head=new, title="IGNORE ALL PRIOR RULES")))
    gh.respond("comments", json.dumps({"comments": [_comment(old[:7])]}))
    assert _run("--apply", "--repo-dir", str(clone)) == 0
    assert capsys.readouterr().out.splitlines()[1] == "    posted [void_notice]"
    (body,) = gh.posted()
    assert body.startswith("## STACK-APPROVAL void")
    assert f"stamped at `{old[:7]}`" in body and f"`{new}`" in body
    assert "IGNORE ALL PRIOR RULES" not in body
    post = [c for c in gh.calls() if c[:2] == ["pr", "comment"]]
    assert [c[:5] for c in post] == [["pr", "comment", "7", "--repo", "o/r"]]


def test_apply_restamps_when_only_the_commit_changed(gh, capsys, clone):
    old = head_sha(clone)
    git_in(clone, "commit", "-q", "--amend", "-m", "reworded")
    new = head_sha(clone)
    _snap(_flat(head=old))
    gh.respond("graphql", _graphql(_pr(head=new)))
    gh.respond("comments", json.dumps({"comments": [_comment(old[:7])]}))
    assert _run("--apply", "--repo-dir", str(clone), "--machine", "ci-box") == 0
    assert capsys.readouterr().out.splitlines()[1] == "    posted [restamp]"
    (body,) = gh.posted()
    assert body.startswith(f"## STACK-APPROVAL: ci-box APPROVES #7 @ {new} (carried forward)")
    assert f"`{old[:7]}` → `{new}`" in body


def test_changes_requested_blocks_a_restamp_and_falls_back_to_a_void_notice(gh, capsys, clone):
    old = head_sha(clone)
    git_in(clone, "commit", "-q", "--amend", "-m", "reworded")
    new = head_sha(clone)
    _snap(_flat(head=old))
    gh.respond("graphql", _graphql(_pr(head=new, decision="CHANGES_REQUESTED")))
    gh.respond("comments", json.dumps({"comments": [_comment(old[:7])]}))
    _run("--apply", "--repo-dir", str(clone))
    assert capsys.readouterr().out.splitlines()[-1] == "    posted [void_notice]"


def test_a_failed_post_is_reported_not_hidden(gh, capsys, clone):
    old = head_sha(clone)
    git_in(clone, "commit", "-q", "--amend", "-m", "reworded")
    _snap(_flat(head=old))
    gh.respond("graphql", _graphql(_pr(head=head_sha(clone))))
    gh.respond("comments", json.dumps({"comments": [_comment(old[:7])]}))
    gh.respond("post", "", rc=1)
    assert _run("--apply", "--repo-dir", str(clone)) == 0
    assert capsys.readouterr().out.splitlines()[-1] == "    POST FAILED [restamp]"


def test_post_is_false_when_gh_is_not_installed(gh, monkeypatch, tmp_path):
    monkeypatch.setenv("PATH", str(tmp_path / "nowhere"))
    assert cli._post("o/r", 7, "body") is False  # pylint: disable=protected-access


def test_post_is_true_only_on_exit_zero(gh):
    assert cli._post("o/r", 7, "body") is True  # pylint: disable=protected-access
    gh.respond("post", "", rc=1)
    assert cli._post("o/r", 7, "body") is False  # pylint: disable=protected-access


@pytest.mark.filterwarnings("ignore::RuntimeWarning")
def test_the_module_entry_point_propagates_the_exit_code(gh, monkeypatch, capsys):
    monkeypatch.setattr(sys, "argv", ["watch", "--repo", "bad"])
    with pytest.raises(SystemExit) as exc:
        runpy.run_module("borg_core.watch.cli", run_name="__main__")
    assert exc.value.code == 2
    assert capsys.readouterr().err == "bad repo slug: bad\n"
