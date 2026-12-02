"""End-to-end tests of `borg_core.gh.cli` against a fake `gh` executable on PATH.

The fake reads a scenario from `$FAKE_GH_DIR/scenario.json` and appends every argv to `calls.jsonl`:

    views[n]        list of `gh pr view` JSON payloads; consumed in order, the last one repeats
    update_branch[n] / rerun[n] / merge[n]   {"rc": int, "stderr": str}; default rc 0
"""

from __future__ import annotations

import json
import os
import stat
import sys
import time
import types

import pytest

from borg_core.gh import cli, core
from borg_core.gh import land as land_mod

FAKE = """#!/usr/bin/env python3
import json, os, sys
d = os.environ["FAKE_GH_DIR"]
argv = sys.argv[1:]
with open(os.path.join(d, "calls.jsonl"), "a") as f:
    f.write(json.dumps(argv) + "\\n")
sc = json.load(open(os.path.join(d, "scenario.json")))
def reply(table, key):
    r = sc.get(table, {}).get(key, {})
    sys.stderr.write(r.get("stderr", ""))
    sys.stdout.write(r.get("stdout", ""))
    sys.exit(r.get("rc", 0))
def nth(table, n):
    pos = os.path.join(d, table + "-pos-" + n)
    i = int(open(pos).read()) if os.path.exists(pos) else 0
    seq = sc[table][n]
    open(pos, "w").write(str(i + 1))
    return seq[min(i, len(seq) - 1)]
if argv[:2] == ["pr", "view"]:
    print(json.dumps(nth("views", argv[2])))
    sys.exit(0)
if argv[:2] == ["pr", "diff"]:
    r = nth("diffs", argv[2])
    sys.stderr.write(r.get("stderr", ""))
    sys.stdout.write(r.get("stdout", ""))
    sys.exit(r.get("rc", 0))
if argv[:2] == ["pr", "checks"]:
    reply("checks", argv[2])
if argv[:2] == ["pr", "comment"]:
    reply("comment", argv[2])
if argv[:2] == ["repo", "view"]:
    reply("repo_view", "settings")
if argv[:2] == ["pr", "update-branch"]:
    reply("update_branch", argv[2])
if argv[:2] == ["pr", "merge"]:
    reply("merge", argv[2])
if argv[:2] == ["run", "rerun"]:
    reply("rerun", argv[2])
sys.stderr.write("fake gh: unexpected " + repr(argv))
sys.exit(97)
"""

OK = {
    "__typename": "CheckRun",
    "name": "ci",
    "status": "COMPLETED",
    "conclusion": "SUCCESS",
    "startedAt": "2026-10-13T10:00:00Z",
    "detailsUrl": "https://github.com/o/r/actions/runs/555/job/9",
}
FAIL = dict(OK, name="lint", conclusion="FAILURE")
PEND = {
    "__typename": "CheckRun",
    "name": "ci",
    "status": "IN_PROGRESS",
    "conclusion": "",
    "startedAt": "2026-10-13T10:00:00Z",
}
NORUNNER = dict(OK, name="ci", conclusion="CANCELLED", startedAt="0001-01-01T00:00:00Z")


def view(checks, head="aaa", merge_state="CLEAN", state="OPEN"):
    return {
        "statusCheckRollup": checks,
        "headRefOid": head,
        "mergeStateStatus": merge_state,
        "state": state,
        "mergeCommit": None,
    }


@pytest.fixture
def fake(tmp_path, monkeypatch):
    bindir = tmp_path / "bin"
    bindir.mkdir()
    gh = bindir / "gh"
    gh.write_text(FAKE.replace("#!/usr/bin/env python3", f"#!{sys.executable}"))
    gh.chmod(gh.stat().st_mode | stat.S_IXUSR)
    state = tmp_path / "state"
    state.mkdir()
    monkeypatch.setenv("PATH", f"{bindir}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("FAKE_GH_DIR", str(state))

    class Fake:
        def scenario(self, **kw):
            (state / "scenario.json").write_text(json.dumps(kw))

        def calls(self):
            p = state / "calls.jsonl"
            return [json.loads(x) for x in p.read_text().splitlines()] if p.exists() else []

        def mutating(self):
            return [c for c in self.calls() if c[:2] != ["pr", "view"]]

    return Fake()


FAST = ["--interval", "0.01", "--timeout", "0.3"]


def run(capsys, *argv):
    rc = cli.main(list(argv))
    out = capsys.readouterr()
    return rc, out.out, out.err


def test_gate_green(fake, capsys):
    fake.scenario(views={"7": [view([OK, dict(OK, name="skipped", conclusion="SKIPPED")])]})
    rc, out, err = run(capsys, "gate", "7", "--json")
    doc = json.loads(out)
    assert rc == 0 and doc["verdict"] == "green" and doc["checks"]["pass"] == 2 and doc["head"] == "aaa"
    assert "#7" in err


def test_gate_failing_names_the_check(fake, capsys):
    fake.scenario(views={"7": [view([OK, FAIL])]})
    rc, out, _ = run(capsys, "gate", "7", "--json")
    assert rc == 1 and json.loads(out)["failing"] == ["lint"]


def test_gate_pending(fake, capsys):
    fake.scenario(views={"7": [view([PEND])]})
    rc, out, _ = run(capsys, "gate", "7", "--json")
    assert rc == 2 and json.loads(out)["checks"]["pending"] == 1


def test_gate_cancelled_without_runner_is_exit_3_but_cancelled_after_start_is_failing(fake, capsys):
    fake.scenario(views={"7": [view([NORUNNER])], "8": [view([dict(NORUNNER, startedAt="2026-10-13T10:00:00Z")])]})
    assert run(capsys, "gate", "7", "--json")[0] == 3
    assert run(capsys, "gate", "8", "--json")[0] == 1


def test_gate_wait_times_out_with_exit_2_after_polling(fake, capsys):
    fake.scenario(views={"7": [view([PEND])]})
    rc, _, _ = run(capsys, "gate", "7", "--wait", "--json", *FAST)
    assert rc == 2 and len(fake.calls()) > 2


def test_gate_wait_returns_when_checks_turn_green(fake, capsys):
    fake.scenario(views={"7": [view([PEND]), view([PEND]), view([OK])]})
    rc, _, _ = run(capsys, "gate", "7", "--wait", "--json", *FAST)
    assert rc == 0


def test_gate_passes_repo_through(fake, capsys):
    fake.scenario(views={"7": [view([OK])]})
    run(capsys, "gate", "7", "--repo", "o/r", "--json")
    assert fake.calls()[0][-2:] == ["--repo", "o/r"]


def test_train_happy_path_orders_prs_and_pins_head(fake, capsys):
    fake.scenario(views={"1": [view([OK], head="h1")], "2": [view([OK], head="h2")]})
    rc, out, _ = run(capsys, "merge-train", "1", "2", "--yes", *FAST)
    report = json.loads(out)
    assert rc == 0 and [r["n"] for r in report if r["action"] == "merge"] == [1, 2]
    merges = [c for c in fake.calls() if c[:2] == ["pr", "merge"]]
    assert merges[0][:3] == ["pr", "merge", "1"] and "--match-head-commit" in merges[0]
    assert merges[0][merges[0].index("--match-head-commit") + 1] == "h1"
    assert {"--squash", "--delete-branch"} <= set(merges[0]) and merges[1][2] == "2"


def test_train_updates_branch_when_behind(fake, capsys):
    fake.scenario(views={"1": [view([OK], merge_state="BEHIND", head="old"), view([OK], head="new")]})
    rc, out, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 0 and ["pr", "update-branch", "1", "--rebase"] in fake.calls()
    merge = [c for c in fake.calls() if c[:2] == ["pr", "merge"]][0]
    assert merge[merge.index("--match-head-commit") + 1] == "new"


def test_train_conflict_stops_with_4_and_leaves_later_prs_untouched(fake, capsys):
    fake.scenario(
        views={"1": [view([OK], merge_state="BEHIND")], "2": [view([OK])]},
        update_branch={"1": {"rc": 1, "stderr": "merge conflict"}},
    )
    rc, out, err = run(capsys, "merge-train", "1", "2", "--yes", *FAST)
    assert rc == 4 and "#1" in err
    assert json.loads(out)[-1]["result"] == "conflict"
    assert not [c for c in fake.calls() if len(c) > 2 and c[2] == "2"]


def test_train_dirty_pr_is_a_conflict_without_calling_update(fake, capsys):
    fake.scenario(views={"1": [view([OK], merge_state="DIRTY")]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 4 and not fake.mutating()


def test_train_pending_times_out_with_2_and_never_merges(fake, capsys):
    fake.scenario(views={"1": [view([PEND])]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 2 and not fake.mutating()


def test_train_reruns_a_runnerless_cancel_once_then_merges(fake, capsys):
    fake.scenario(views={"1": [view([OK]), view([NORUNNER]), view([PEND]), view([OK])]})
    rc, out, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 0
    assert fake.calls().count(["run", "rerun", "555", "--failed"]) == 1
    assert "rerun" in [r["action"] for r in json.loads(out)]


def test_train_second_runnerless_cancel_stops_with_3(fake, capsys):
    fake.scenario(views={"1": [view([NORUNNER])]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 3
    assert fake.calls().count(["run", "rerun", "555", "--failed"]) == 1
    assert not [c for c in fake.calls() if c[:2] == ["pr", "merge"]]


def test_train_head_moved_surfaces_match_head_refusal_as_5(fake, capsys):
    fake.scenario(
        views={"1": [view([OK], head="h1")]},
        merge={"1": {"rc": 1, "stderr": "Head branch was modified. Review and try the merge again."}},
    )
    rc, out, err = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 5 and "re-gate" in err and json.loads(out)[-1]["result"] == "head-moved"


def test_train_stops_at_first_failure(fake, capsys):
    fake.scenario(views={"1": [view([OK])], "2": [view([FAIL])], "3": [view([OK])]})
    rc, out, _ = run(capsys, "merge-train", "1", "2", "3", "--yes", *FAST)
    assert rc == 1
    merged = [c[2] for c in fake.calls() if c[:2] == ["pr", "merge"]]
    assert merged == ["1"] and not [c for c in fake.calls() if len(c) > 2 and c[2] == "3"]
    assert json.loads(out)[-1] == {"n": 2, "action": "wait", "result": "failing", "head": "aaa"}


def test_train_dry_run_makes_no_mutating_calls(fake, capsys):
    fake.scenario(views={"1": [view([OK], merge_state="BEHIND")]})
    rc, out, _ = run(capsys, "merge-train", "1", "--dry-run", *FAST)
    assert rc == 0 and not fake.mutating()
    assert [r["action"] for r in json.loads(out)] == ["update-branch", "merge"]


def test_train_requires_yes_without_a_tty(fake, capsys, monkeypatch):
    fake.scenario(views={"1": [view([OK])]})
    monkeypatch.setattr(sys.stdin, "isatty", lambda: False)
    rc, _, err = run(capsys, "merge-train", "1", *FAST)
    assert rc == 64 and "--yes" in err and not fake.mutating()


def test_gh_failure_is_exit_6(fake, capsys):
    fake.scenario(views={"7": []})
    rc, _, err = run(capsys, "gate", "7")
    assert rc == 6 and "gh" in err


def test_usage_errors_exit_64_not_argparse_2(fake, capsys):
    for argv in (
        ["gate", "abc"],
        ["gate", "7", "--bogus"],
        ["gate", "7", "--required"],
        ["nope", "7"],
        ["gate", "7", "--interval", "-1"],
        ["gate", "7", "--timeout", "-5"],
        ["gate"],
    ):
        with pytest.raises(SystemExit) as e:
            cli.main(argv)
        assert e.value.code == 64, argv


def test_train_refuses_an_empty_head_and_does_not_merge(fake, capsys):
    fake.scenario(views={"1": [dict(view([OK]), headRefOid="")]})
    rc, _, err = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 5 and "head" in err and not fake.mutating()


def test_train_waits_for_a_new_head_after_update_branch(fake, capsys):
    old = view([OK], merge_state="BEHIND", head="old")
    fake.scenario(views={"1": [old, view([OK], head="old"), view([OK], head="old"), view([OK], head="new")]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    merge = [c for c in fake.calls() if c[:2] == ["pr", "merge"]][0]
    assert rc == 0 and merge[merge.index("--match-head-commit") + 1] == "new"


def test_train_never_merges_the_old_head_if_the_head_never_changes(fake, capsys):
    fake.scenario(views={"1": [view([OK], merge_state="BEHIND", head="old"), view([OK], head="old")]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 2 and not [c for c in fake.calls() if c[:2] == ["pr", "merge"]]


def test_train_treats_an_empty_rollup_as_pending_until_checks_register(fake, capsys):
    fake.scenario(views={"1": [view([], head="h"), view([PEND], head="h"), view([OK], head="h")]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 0
    assert len([c for c in fake.calls() if c[:2] == ["pr", "view"]]) >= 3


def test_train_empty_rollup_forever_merges_after_grace_for_repos_without_checks(fake, capsys):
    fake.scenario(views={"1": [view([], head="h")]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", "--interval", "0.01", "--timeout", "5")
    assert rc == 0 and [c for c in fake.calls() if c[:2] == ["pr", "merge"]]


def test_gate_empty_rollup_stays_green_without_wait(fake, capsys):
    fake.scenario(views={"7": [view([])]})
    assert run(capsys, "gate", "7", "--json")[0] == 0


def test_failing_check_is_never_rerun(fake, capsys):
    fake.scenario(views={"1": [view([FAIL, NORUNNER])]})
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 1 and not [c for c in fake.calls() if c[:2] == ["run", "rerun"]]


def test_unrelated_merge_error_is_not_head_moved(fake, capsys):
    fake.scenario(
        views={"1": [view([OK])]},
        merge={"1": {"rc": 1, "stderr": "Pull request is not mergeable: required status check missing"}},
    )
    rc, out, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 6 and json.loads(out)[-1]["result"] == "error"


def test_conflict_appearing_at_merge_time_is_exit_4(fake, capsys):
    fake.scenario(
        views={"1": [view([OK]), view([OK]), view([OK], merge_state="DIRTY")]},
        merge={"1": {"rc": 1, "stderr": "Pull request is not mergeable"}},
    )
    rc, out, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 4 and json.loads(out)[-1]["result"] == "conflict"


def test_closed_pr_is_exit_7_and_never_merged(fake, capsys):
    fake.scenario(views={"1": [view([OK], state="CLOSED")]})
    rc, _, err = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 7 and "closed" in err.lower() and not fake.mutating()


def test_update_branch_non_conflict_failure_is_a_gh_error(fake, capsys):
    fake.scenario(
        views={"1": [view([OK], merge_state="BEHIND")]},
        update_branch={"1": {"rc": 1, "stderr": "HTTP 502 bad gateway"}},
    )
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 6


def test_rerun_refused_while_in_progress_is_pending_not_fatal(fake, capsys):
    fake.scenario(
        views={"1": [view([NORUNNER]), view([PEND]), view([OK])]},
        rerun={"555": {"rc": 1, "stderr": "run 555 is still in progress; cannot be rerun"}},
    )
    rc, _, _ = run(capsys, "merge-train", "1", "--yes", *FAST)
    assert rc == 0


def test_train_timeout_is_train_wide(fake, capsys):
    fake.scenario(views={"1": [view([PEND])], "2": [view([PEND])]})
    t0 = time.monotonic()
    rc, _, _ = run(capsys, "merge-train", "1", "2", "--yes", "--interval", "0.01", "--timeout", "0.3")
    assert rc == 2 and time.monotonic() - t0 < 0.6


def test_help_does_not_claim_workflows_refuse_the_verb(capsys):
    with pytest.raises(SystemExit):
        cli.main(["merge-train", "--help"])
    assert "refuse" not in capsys.readouterr().out.lower()


def test_help_says_merge_train_is_not_for_agents(capsys):
    with pytest.raises(SystemExit) as e:
        cli.main(["merge-train", "--help"])
    assert e.value.code == 0
    assert "never" in capsys.readouterr().out.lower()


# ---- gate: the empty-rollup grace on --wait -------------------------------------------------


def test_gate_wait_empty_rollup_is_not_green_on_the_first_poll(fake, capsys):
    fake.scenario(views={"7": [view([]), view([PEND]), view([OK])]})
    rc, _, _ = run(capsys, "gate", "7", "--wait", *FAST)
    assert rc == 0 and len([c for c in fake.calls() if c[:2] == ["pr", "view"]]) == 3


def test_gate_wait_checks_that_register_failing_are_failing_not_green(fake, capsys):
    fake.scenario(views={"7": [view([]), view([PEND]), view([FAIL])]})
    assert run(capsys, "gate", "7", "--wait", *FAST)[0] == 1


def test_gate_wait_empty_rollup_forever_goes_green_after_the_grace(fake, capsys):
    fake.scenario(views={"7": [view([])]})
    rc, _, _ = run(capsys, "gate", "7", "--wait", "--interval", "0.01", "--timeout", "5")
    assert rc == 0 and len([c for c in fake.calls() if c[:2] == ["pr", "view"]]) == cli.EMPTY_ROLLUP_GRACE_POLLS + 1


def test_gate_an_optional_failing_check_blocks_like_any_other(fake, capsys):
    fake.scenario(views={"7": [view([OK, dict(FAIL, name="optional-lint")])]})
    rc, out, _ = run(capsys, "gate", "7", "--json")
    assert rc == 1 and json.loads(out)["failing"] == ["optional-lint"]
    assert not [c for c in fake.calls() if c[:2] == ["pr", "checks"]]


# ---- land --------------------------------------------------------------------------------------------------

DIFF_A = "diff --git a/f.py b/f.py\nindex 111..222 100644\n--- a/f.py\n+++ b/f.py\n@@ -1,2 +1,2 @@\n x\n-a\n+b\n"
DIFF_A_REBASED = DIFF_A.replace("index 111..222", "index 333..444").replace("@@ -1,2 +1,2 @@", "@@ -5,2 +5,2 @@")
DIFF_B = DIFF_A.replace("+b", "+c")
V, V2 = "a" * 40, "b" * 40
# The exact line gh prints (cli/cli pkg/cmd/pr/merge/merge.go, blockedReason for BEHIND, via the not-mergeable warning)
BEHIND_MSG = "X Pull request o/r#9 is not mergeable: the head branch is not up to date with the base branch."
OUT_OF_DATE = {"merge": {"9": {"rc": 1, "stderr": BEHIND_MSG}}}
ALL = {"squashMergeAllowed": True, "mergeCommitAllowed": True, "rebaseMergeAllowed": True}


def land_scenario(fake, views, diffs=None, settings=None, **extra):
    fake.scenario(
        views={"9": views},
        diffs={"9": diffs or [{"stdout": DIFF_A}]},
        repo_view={"settings": {"stdout": json.dumps(settings or ALL)}},
        **extra,
    )


@pytest.fixture
def saved(tmp_path):
    path = tmp_path / "saved.diff"
    path.write_text(DIFF_A)
    return str(path)


def land(capsys, saved_path, *extra):
    rc, out, err = run(capsys, "land", "9", "--sha", V, "--diff", saved_path, "--json", *extra)
    return rc, (json.loads(out) if out.strip() else {}), err


def merge_calls(fake):
    return [c for c in fake.calls() if c[:2] == ["pr", "merge"]]


def test_land_merges_pinned_to_the_verified_sha_and_never_admin(fake, capsys, saved):
    land_scenario(fake, [view([OK], head=V)])
    rc, doc, _ = land(capsys, saved)
    assert rc == 0 and doc["result"] == "merged" and doc["method"] == "squash"
    assert merge_calls(fake) == [["pr", "merge", "9", "--squash", "--match-head-commit", V]]
    assert not [c for c in fake.calls() if "--admin" in c]


@pytest.mark.parametrize(
    "settings, flag",
    [
        ({"squashMergeAllowed": True, "mergeCommitAllowed": True, "rebaseMergeAllowed": True}, "--squash"),
        ({"squashMergeAllowed": False, "mergeCommitAllowed": True, "rebaseMergeAllowed": True}, "--merge"),
        ({"squashMergeAllowed": False, "mergeCommitAllowed": False, "rebaseMergeAllowed": True}, "--rebase"),
    ],
)
def test_land_uses_the_first_allowed_method_squash_then_merge_then_rebase(fake, capsys, saved, settings, flag):
    land_scenario(fake, [view([OK], head=V)], settings=settings)
    assert land(capsys, saved)[0] == 0
    assert merge_calls(fake)[0][3] == flag


def test_land_with_no_allowed_method_is_a_gh_error_and_never_merges(fake, capsys, saved):
    none = {"squashMergeAllowed": False, "mergeCommitAllowed": False, "rebaseMergeAllowed": False}
    land_scenario(fake, [view([OK], head=V)], settings=none)
    assert land(capsys, saved)[0] == 6 and not merge_calls(fake)


def test_land_head_moved_with_the_same_diff_is_exit_2_and_names_the_new_head(fake, capsys, saved):
    land_scenario(fake, [view([OK], head=V2)], diffs=[{"stdout": DIFF_A_REBASED}])
    rc, doc, _ = land(capsys, saved)
    assert rc == 2 and doc["result"] == "same-diff" and doc["head"] == V2 and not merge_calls(fake)


def test_land_head_moved_with_a_different_diff_is_exit_1(fake, capsys, saved):
    land_scenario(fake, [view([OK], head=V2)], diffs=[{"stdout": DIFF_B}])
    rc, doc, _ = land(capsys, saved)
    assert rc == 1 and doc["result"] == "new-diff" and not merge_calls(fake)


def test_land_an_indentation_only_change_is_a_new_diff(fake, capsys, tmp_path):
    spaced = DIFF_A.replace("+b", "+    b")
    tabbed = DIFF_A.replace("+b", "+\tb")
    path = tmp_path / "saved.diff"
    path.write_text(spaced)
    land_scenario(fake, [view([OK], head=V2)], diffs=[{"stdout": tabbed}])
    assert land(capsys, str(path))[0] == 1


MODE = "diff --git a/g.sh b/g.sh\nold mode 100644\nnew mode 100755\n"
BINARY = "diff --git a/b.bin b/b.bin\nindex 111..222 100644\nBinary files a/b.bin and b/b.bin differ\n"
CHANGED = [("", MODE), (MODE, MODE.replace("100755", "120000")), (BINARY, BINARY)]


@pytest.mark.parametrize("saved_extra, live_extra", CHANGED)
def test_land_a_binary_only_or_mode_only_head_move_is_a_new_diff(fake, capsys, tmp_path, saved_extra, live_extra):
    path = tmp_path / "saved.diff"
    path.write_text(DIFF_A + saved_extra)
    land_scenario(fake, [view([OK], head=V2)], diffs=[{"stdout": DIFF_A_REBASED + live_extra}])
    assert land(capsys, str(path))[0] == 1 and not merge_calls(fake)


def test_compare_diffs_sees_a_mode_move_without_relying_on_the_patch_id():
    assert core.compare_diffs("p", "p", DIFF_A + MODE, DIFF_A + MODE.replace("100755", "120000")) == core.NEW_DIFF
    assert core.compare_diffs("p", "p", DIFF_A + MODE, DIFF_A + MODE) == core.SAME_DIFF
    assert core.compare_diffs("p", "p", DIFF_A, DIFF_A + MODE) == core.NEW_DIFF


@pytest.mark.parametrize("live", [{"stdout": ""}, {"stdout": "  \n"}, {"rc": 1, "stderr": "diff too large"}])
def test_land_an_empty_or_failed_live_diff_is_exit_3_never_same(fake, capsys, saved, live):
    land_scenario(fake, [view([OK], head=V2)], diffs=[live])
    rc, doc, _ = land(capsys, saved)
    assert rc == 3 and doc["result"] == "unreadable" and not merge_calls(fake)


def test_land_an_empty_or_missing_saved_diff_is_exit_3_even_when_the_head_matches(fake, capsys, tmp_path):
    land_scenario(fake, [view([OK], head=V)])
    empty = tmp_path / "empty.diff"
    empty.write_text("")
    assert land(capsys, str(empty))[0] == 3
    assert land(capsys, str(tmp_path / "missing.diff"))[0] == 3
    assert not merge_calls(fake)


def test_land_a_head_that_keeps_moving_while_the_diff_is_read_is_exit_3(fake, capsys, saved):
    heads = [view([OK], head=f"{i:040x}") for i in range(10)]
    land_scenario(fake, heads)
    assert land(capsys, saved)[0] == 3 and not merge_calls(fake)


def test_land_refused_with_a_moved_head_goes_through_the_same_diff_rule_whatever_the_status(fake, capsys, saved):
    refusal = {"merge": {"9": {"rc": 1, "stderr": "Head branch was modified"}}}
    views = [view([OK], head=V), view([OK], head=V2, merge_state="CLEAN")]
    land_scenario(fake, views, diffs=[{"stdout": DIFF_A_REBASED}], **refusal)
    rc, doc, _ = land(capsys, saved)
    assert rc == 2 and doc["head"] == V2
    assert not [c for c in fake.calls() if c[:2] == ["pr", "update-branch"]]


def test_land_refused_and_behind_updates_by_merge_then_exits_5_for_a_re_gate(fake, capsys, saved):
    views = [view([OK], head=V), view([OK], head=V, merge_state="BEHIND"), view([OK], head=V2)]
    land_scenario(fake, views, diffs=[{"stdout": DIFF_A_REBASED}], **OUT_OF_DATE)
    rc, doc, _ = land(capsys, saved)
    assert rc == 5 and doc["result"] == "base-merged" and doc["head"] == V2
    assert [c for c in fake.calls() if c[:2] == ["pr", "update-branch"]] == [["pr", "update-branch", "9"]]


def test_land_behind_with_a_changed_diff_after_the_update_is_exit_7_and_never_tallies(fake, capsys, saved):
    views = [view([OK], head=V), view([OK], head=V, merge_state="BEHIND"), view([OK], head=V2)]
    land_scenario(fake, views, diffs=[{"stdout": DIFF_B}], **OUT_OF_DATE)
    rc, doc, _ = land(capsys, saved)
    assert rc == 7 and doc["result"] == "base-merged-new-diff" and doc["head"] == V2
    assert not [c for c in fake.calls() if c[:2] == ["pr", "comment"]]


def test_land_update_branch_wait_uses_a_monotonic_deadline_not_summed_sleeps(fake, capsys, saved, monkeypatch):
    now: list[float] = [0.0]

    def clock() -> float:
        now[0] += 10.0
        return now[0]

    monkeypatch.setattr(land_mod, "time", types.SimpleNamespace(monotonic=clock, sleep=lambda _s: None))
    extra = {**OUT_OF_DATE, "update_branch": {"9": {"rc": 0, "stdout": "Updating pull request branch."}}}
    land_scenario(fake, [view([OK], head=V, merge_state="BEHIND")], **extra)
    assert land(capsys, saved)[0] == 4
    assert len([c for c in fake.calls() if c[:2] == ["pr", "view"]]) < 10


def test_land_update_branch_failure_is_exit_4_with_its_message(fake, capsys, saved):
    extra = {**OUT_OF_DATE, "update_branch": {"9": {"rc": 1, "stderr": "merge conflict"}}}
    land_scenario(fake, [view([OK], head=V), view([OK], head=V, merge_state="BEHIND")], **extra)
    rc, _, err = land(capsys, saved)
    assert rc == 4 and "merge conflict" in err


def test_land_update_branch_that_never_moves_the_head_is_exit_4_with_gh_s_message(fake, capsys, saved, monkeypatch):
    monkeypatch.setattr(land_mod, "UPDATE_WAIT_S", 0.05)
    monkeypatch.setattr(land_mod, "UPDATE_POLL_S", 0.01)
    extra = {**OUT_OF_DATE, "update_branch": {"9": {"rc": 0, "stdout": "Updating pull request branch."}}}
    land_scenario(fake, [view([OK], head=V, merge_state="BEHIND")], **extra)
    rc, _, err = land(capsys, saved)
    assert rc == 4 and "Updating pull request branch." in err


def test_land_update_branch_polls_until_the_head_changes(fake, capsys, saved, monkeypatch):
    monkeypatch.setattr(land_mod, "UPDATE_POLL_S", 0.01)
    behind = view([OK], head=V, merge_state="BEHIND")
    land_scenario(
        fake, [behind, behind, behind, behind, view([OK], head=V2)], diffs=[{"stdout": DIFF_A_REBASED}], **OUT_OF_DATE
    )
    assert land(capsys, saved)[0] == 5


def test_land_a_refusal_for_something_else_on_a_behind_branch_is_exit_4_and_never_updates(fake, capsys, saved):
    extra = {
        "merge": {"9": {"rc": 1, "stderr": "Pull request is not mergeable: at least 1 approving review is required"}}
    }
    land_scenario(fake, [view([OK], head=V), view([OK], head=V, merge_state="BEHIND")], **extra)
    rc, _, err = land(capsys, saved)
    assert rc == 4 and "approving review" in err
    assert not [c for c in fake.calls() if c[:2] == ["pr", "update-branch"]]


def test_land_any_other_refusal_exits_4_with_gh_s_message_and_no_admin_retry(fake, capsys, saved):
    extra = {"merge": {"9": {"rc": 1, "stderr": "Required status check is expected"}}}
    land_scenario(fake, [view([OK], head=V, merge_state="BLOCKED")], **extra)
    rc, _, err = land(capsys, saved)
    assert rc == 4 and "Required status check" in err
    assert len(merge_calls(fake)) == 1 and not [c for c in fake.calls() if "--admin" in c]


@pytest.mark.parametrize("sha", [V[:12], V.upper(), "v", V + "0"])
def test_land_and_tally_refuse_anything_but_a_full_40_hex_sha(fake, capsys, saved, sha):
    assert run(capsys, "land", "9", "--sha", sha, "--diff", saved)[0] == 64
    assert run(capsys, "tally", "9", "--round", "--sha", sha)[0] == 64
    assert not fake.calls()


def test_land_requires_sha_and_diff(fake, capsys):
    assert run(capsys, "land", "9", "--sha", V)[0] == 64
    assert run(capsys, "land", "9", "--diff", "x")[0] == 64


# ---- tally -------------------------------------------------------------------------------------------------


def counter(rounds, moves, fixes, sha="old"):
    return f"borg-verify: counters rounds {rounds}/3, head moves {moves}/2, fix attempts {fixes}/2 at {sha}"


def comments(*bodies):
    return {"statusCheckRollup": [], "comments": [{"body": b} for b in bodies]}


def posted(fake):
    return [c[c.index("--body") + 1] for c in fake.calls() if c[:2] == ["pr", "comment"]]


def test_tally_starts_from_zero_and_posts_the_new_counters(fake, capsys):
    fake.scenario(views={"9": [comments("looks good")]})
    rc, out, _ = run(capsys, "tally", "9", "--round", "--sha", V, "--json")
    assert rc == 0 and json.loads(out)["rounds"] == 1
    assert posted(fake) == [counter(1, 0, 0, V)]


def test_tally_reads_a_hand_edited_counter_comment_that_starts_with_whitespace(fake, capsys):
    bodies = (counter(1, 0, 0), "\n  " + counter(2, 1, 1) + "\n")
    fake.scenario(views={"9": [comments(*bodies)]})
    assert run(capsys, "tally", "9", "--head-move", "--sha", V, "--json")[0] == 0
    assert posted(fake) == [counter(2, 2, 1, V)]


def test_tally_carries_the_latest_counter_comment_and_skips_other_borg_verify_comments(fake, capsys):
    bodies = (counter(1, 0, 0), counter(2, 1, 1), "borg-verify: contract-macos local run passed at abc")
    fake.scenario(views={"9": [comments(*bodies)]})
    assert run(capsys, "tally", "9", "--head-move", "--sha", V, "--json")[0] == 0
    assert posted(fake) == [counter(2, 2, 1, V)]


def test_tally_counts_each_counter_per_pr_in_one_call(fake, capsys):
    fake.scenario(views={"9": [comments(counter(0, 0, 0))]})
    assert run(capsys, "tally", "9", "--round", "--fix", "--sha", V, "--json")[0] == 0
    assert posted(fake) == [counter(1, 0, 1, V)]
    assert all(c[2] == "9" for c in fake.calls())


@pytest.mark.parametrize(
    "state, flag, code, name",
    [
        (counter(3, 0, 0), "--round", 2, "rounds"),
        (counter(0, 2, 0), "--head-move", 3, "head-moves"),
        (counter(0, 0, 2), "--fix", 4, "fix-attempts"),
        (counter(3, 0, 0), "--fix", 2, "rounds"),
    ],
)
def test_tally_a_ceiling_exits_with_its_own_code_and_posts_nothing(fake, capsys, state, flag, code, name):
    fake.scenario(views={"9": [comments(state)]})
    rc, out, _ = run(capsys, "tally", "9", flag, "--sha", V, "--json")
    assert rc == code and json.loads(out)["exceeded"] == name and not posted(fake)


def test_tally_the_last_allowed_round_head_move_and_fix_still_record(fake, capsys):
    fake.scenario(views={"9": [comments(counter(2, 1, 1))]})
    assert run(capsys, "tally", "9", "--round", "--head-move", "--fix", "--sha", V, "--json")[0] == 0
    assert posted(fake) == [counter(3, 2, 2, V)]


def test_tally_without_a_flag_reads_and_posts_nothing(fake, capsys):
    fake.scenario(views={"9": [comments(counter(2, 1, 0))]})
    rc, out, _ = run(capsys, "tally", "9", "--json")
    assert rc == 0 and json.loads(out) == {"n": 9, "rounds": 2, "head_moves": 1, "fix_attempts": 0}
    assert not posted(fake)


def test_tally_an_unreadable_counter_comment_is_exit_6_never_a_restart_at_zero(fake, capsys):
    fake.scenario(views={"9": [comments("borg-verify: counters rounds many")]})
    assert run(capsys, "tally", "9", "--round", "--sha", V, "--json")[0] == 6 and not posted(fake)


def test_tally_a_failed_post_is_exit_6(fake, capsys):
    fake.scenario(views={"9": [comments()]}, comment={"9": {"rc": 1, "stderr": "HTTP 403"}})
    assert run(capsys, "tally", "9", "--round", "--sha", V, "--json")[0] == 6


def test_tally_recording_without_a_sha_is_a_usage_error(fake, capsys):
    assert run(capsys, "tally", "9", "--round")[0] == 64


def test_gate_json_names_the_runs_to_rerun_for_a_runnerless_cancel(fake, capsys):
    fake.scenario(views={"7": [view([NORUNNER, OK])]})
    rc, out, _ = run(capsys, "gate", "7", "--json")
    assert rc == 3 and json.loads(out)["rerun_run_ids"] == ["555"]
