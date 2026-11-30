"""`opens_pr`: shlex finds `gh pr create` as a command; a quoted or echoed mention is not one."""

from __future__ import annotations

import pytest

from borg_core.spend.create import UNBOUNDED, opens_pr, pr_count

HEREDOC_BODY = 'BODY="$(cat <<\'EOF\'\nDon\'t stop\nEOF\n)"; gh pr create --title t --body "$BODY"'


@pytest.mark.parametrize(
    "command",
    [
        "gh pr create --title x",
        "gh pr new --fill",
        "/opt/homebrew/bin/gh pr create",
        "gh -R o/r pr create",
        "cd /x && gh pr create --fill",
        "echo hi 2>&1; gh pr create",
        "git push -u origin b && gh pr create --fill | tail -1",
        "gh pr checks --watch || gh pr create",
        "&gh pr create",
        "git add .\ngit commit -q -m x\ngh pr create --fill",
        'url="$(gh pr create --fill)"',
        "echo `gh pr create --fill`",
        "(gh pr create --fill)",
        'bash -c "gh pr create --fill"',
        'bash -o pipefail -c "gh pr create"',
        "zsh -lc 'gh pr create'",
        "eval 'gh pr create'",
        "sudo -u bot gh pr create",
        "timeout -s KILL 60 gh pr create",
        "nice -n 5 gh pr create",
        "time -p gh pr create",
        "x=$((1<<2)); gh pr create --fill",
        "cat <<EOF | bash\ngh pr create --fill\nEOF",
        "gh api -X POST repos/o/r/pulls -f title=t -f head=b -f base=main",
        "gh api repos/o/r/pulls -f title=t -f head=b -f base=main",
        "gh api --method=POST repos/o/r/pulls/",
        "gh api -X GET repos/o/r/pulls -f state=open -X POST",
        "gh api repos/o/r/pulls --input pr.json",
        "gh api repos/o/r/pulls --input=pr.json",
        "gh api repos/o/r/pulls --field=title=t",
        "gh api repos/o/r/pulls --raw-field=title=t",
        "gh api repos/o/r/pulls -ftitle=t",
        "gh api repos/o/r/pulls -Ftitle=t",
        "gh api -XPOST repos/o/r/pulls",
        "gh api -X=POST repos/o/r/pulls",
        "git push -u origin fix#563 && gh pr create --fill",
        "echo 'x' # a note\ngh pr create --fill",
        'git commit -qm "#563 fix" && gh pr create --fill',
        'echo "a # b" && gh pr create --fill',
        "URL=`gh pr create --fill`",
        "echo `gh pr create`",
        'x="`gh pr create --fill`"',
        "gh pr \\\n  create --fill --base main",
        "gh pr create \\\n  --fill",
        "/bin/bash -c 'gh pr create'",
        "sh -c 'gh pr create'",
        "sudo bash -lc 'gh pr create'",
        "env X=1 zsh -c 'gh pr create'",
    ],
)
def test_a_command_that_runs_gh_pr_create_opens_a_pr(command):
    assert opens_pr(command) is True


@pytest.mark.parametrize(
    "command",
    [
        "gh pr view 5",
        "gh pr checks 5 --watch",
        "gh pr merge 5 --squash",
        "grep -rn 'gh pr create' docs",
        'echo "run gh pr create now"',
        "cat <<< 'gh pr create'",
        "ghost pr create",
        "echo gh; pr create",
        "make test",
        "gh pr list --search create",
        "gh api -X GET repos/o/r/pulls -f state=open",
        "gh api --method GET repos/o/r/pulls",
        "gh api repos/o/r/pulls",
        "gh api -X POST repos/o/r/issues -f title=t",
        "gh api -X PATCH repos/o/r/pulls/5 -f state=closed",
        "gh api -XGET repos/o/r/pulls --field=state=open",
        "gh api repos/o/r/pulls -H 'Accept: x' -q .[].number",
        "echo hi # gh pr create",
        "# gh pr create\nls",
        "echo `gh pr view 5`",
        "gh pr \\\n  view 5",
        "grep -c 'gh pr create' notes.md",
        "git -c x=y log --grep 'gh pr create'",
        "psql -c 'gh pr create'",
        "",
    ],
)
def test_a_command_that_only_mentions_it_or_reads_a_pr_opens_none(command):
    assert opens_pr(command) is False


def test_an_apostrophe_in_a_heredoc_body_does_not_hide_the_create():
    """Round-3 finding 1: the quote the body opens never closes, so shlex gives up; the raw words still show it."""
    assert opens_pr(HEREDOC_BODY) is True
    assert opens_pr("cat <<'EOF'\nDon't gh pr view\nEOF") is False


def test_a_quote_a_heredoc_body_leaves_odd_does_not_swallow_the_lines_after_it():
    """A line is read on its own: four quotes in all pair up across lines on a whole-text read and hide the create."""
    body = "python3 - <<'EOF'\ns = 'a'b'\nEOF\ngit push -q && gh pr create --title y'"
    assert opens_pr(body) is True
    assert opens_pr(body.replace("gh pr create", "gh pr view")) is False


def test_a_command_shlex_cannot_read_is_never_an_error():
    assert opens_pr("echo 'unterminated") is False
    assert opens_pr("gh pr create --title 'unterminated") is True


@pytest.mark.parametrize(
    "command",
    [
        "env -S 'gh pr create --fill'",
        "printf '%s\\n' 'gh pr create --fill' | bash",
        "bash <<< 'gh pr create'",
        "echo $((1<<2)) | script -q /dev/null 'gh pr create'",
    ],
)
def test_a_create_hidden_in_one_quoted_word_is_a_known_gap(command):
    """Round-3 finding 7, left open on purpose: reading it means telling `bash` from `grep`, which is the shell."""
    assert opens_pr(command) is False


@pytest.mark.parametrize(
    "command,count",
    [
        ("gh pr create --fill", 1),
        ("gh pr create --fill && gh pr create --fill", 2),
        ("gh api repos/o/r/pulls -f title=t", 1),
        ("gh pr create --fill && gh pr merge --auto && gh pr checks 5", 1),
        ("gh pr view 5", 0),
        ("for b in a b c; do gh pr create --head $b; done", UNBOUNDED),
        ("for b in a b c\ndo\n  gh pr create --head $b\ndone", UNBOUNDED),
        ("ls | xargs -n1 gh pr create --head", UNBOUNDED),
    ],
)
def test_a_call_holds_as_many_creates_as_it_runs(command, count):
    assert pr_count(command) == count


@pytest.mark.parametrize(
    "command",
    [
        "gh pr create --fill && gh pr view 550 --json url -q .url",
        "gh pr create --fill || gh pr view --json url -q .url",
        "gh pr view 550 --json url -q .url; gh pr create --fill",
        "gh pr create --fill && gh pr edit 5 --add-label x",
        "gh pr create --fill; gh pr list --json url -q '.[].url'",
        "gh pr create --fill; gh api repos/o/r/pulls/550",
        "gh pr create --fill; gh search prs foo",
        "x=$(gh pr view 550 --json url -q .url); gh pr create --fill",
        "git push -q\ngh pr create --fill\ngh pr view 550 --json url -q .url",
    ],
)
def test_a_create_beside_another_command_that_prints_a_pr_url_counts_none(command):
    """The create's own line cannot be told from the other command's, so count none; --cross-check lists the PR."""
    assert opens_pr(command) is True
    assert pr_count(command) == 0
