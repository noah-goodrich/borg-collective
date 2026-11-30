"""`pr_count`: shlex finds `gh pr create` as a command; a quoted or echoed mention is not one."""

from __future__ import annotations

import pytest

from borg_core.spend.create import UNBOUNDED, pr_count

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
    assert pr_count(command) > 0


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
    assert pr_count(command) == 0


def test_an_apostrophe_in_a_heredoc_body_does_not_hide_the_create():
    """Round-3 finding 1: the quote the body opens never closes, so shlex gives up; the raw words still show it."""
    assert pr_count(HEREDOC_BODY) > 0
    assert pr_count("cat <<'EOF'\nDon't gh pr view\nEOF") == 0


def test_a_quote_a_heredoc_body_leaves_odd_does_not_swallow_the_lines_after_it():
    """A line is read on its own: four quotes in all pair up across lines on a whole-text read and hide the create."""
    body = "python3 - <<'EOF'\ns = 'a'b'\nEOF\ngit push -q && gh pr create --title y'"
    assert pr_count(body) > 0
    assert pr_count(body.replace("gh pr create", "gh pr view")) == 0


def test_a_command_shlex_cannot_read_is_never_an_error():
    assert pr_count("echo 'unterminated") == 0
    assert pr_count("gh pr create --title 'unterminated") > 0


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
    assert pr_count(command) == 0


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
    assert pr_count(command) == 0


TITLE_WITH_API = 'gh pr create --title "Fix api retry" --body "$(cat <<\'EOF\'\nDon\'t drop the retry\nEOF\n)"'


@pytest.mark.parametrize(
    "command",
    [
        TITLE_WITH_API,
        'gh pr create --title "Fix api retry" --body "$(cat <<\'EOF\'',
        'gh pr create --title "Search view list status" --body "x',
        "gh pr create --title 'api search' --body 'x",
        'git push -q && gh pr create --title "gh api" --body "$(cat <<\'EOF\'\nbody\nEOF\n',
    ],
)
def test_a_create_title_that_names_another_gh_command_does_not_zero_the_count(command):
    """Round-5 finding 1: the raw fallback read `api` in the create's own title as a second gh command."""
    assert pr_count(command) == 1


@pytest.mark.parametrize(
    "command",
    [
        'gh pr create --title "x" --body "$(cat <<\'EOF\'\n)" && gh pr view 5',
        'gh pr create --title "x" --body "oops && gh api repos/o/r',
        'echo "a" | gh pr create --title "x" --body "oops; gh pr list',
        '(gh pr create --title "x" --body "oops $(gh search prs',
        'gh pr create --title "x" --body "oops `gh pr status',
    ],
)
def test_a_raw_line_still_counts_another_gh_command_that_starts_after_a_separator(command):
    assert pr_count(command) == 0


@pytest.mark.parametrize(
    "command",
    [
        'gh pr create --title "Do it" --body "x"  # do the thing',
        'gh pr create --title "what to do" --body "y"',
        "gh pr create --title t --body \"$(cat <<'EOF'\nWe do not xargs this\nEOF\n)\"",
        'gh pr create --title "x" --body "to do\nfor later: do it"',
        'gh pr create --title "xargs in the title" --body "x',
        'gh pr create --title "the do word" --body "x',
        "git push -q\n# for x in y; do\ngh pr create --fill",
        "gh pr create --fill  # xargs\n# find . -exec x ()  {",
        'echo "foo() {" && gh pr create --fill',
    ],
)
def test_the_word_do_in_a_comment_title_or_body_does_not_uncap_a_create(command):
    """Round-5 finding 2: `_REPEAT` searched the raw text, so `do`, `xargs` and `-exec` in prose removed the cap."""
    assert pr_count(command) == 1


@pytest.mark.parametrize(
    "command",
    [
        "for b in a b; do gh pr create --head $b; done",
        "for b in a b\ndo\n  gh pr create --head $b\ndone",
        "while read b; do gh pr create --head $b; done < branches",
        "until false; do gh pr create --fill; done",
        "ls | xargs -n1 gh pr create --head",
        "ls | /usr/bin/xargs -n1 gh pr create --head",
        "ls | parallel gh pr create --head",
        "find . -name b -exec gh pr create --head {} \\;",
        "mk() { gh pr create --head $1; }; mk a; mk b",
        "function mk { gh pr create --head $1; }; mk a",
        "ls | xargs -n1 sh -c 'gh pr create --head \"$0\"'",
        'for b in a b; do gh pr create --title "x" --body "y',
        "ls | xargs -n1 gh pr create --title x --body 'y",
    ],
)
def test_a_loop_function_or_xargs_command_word_still_uncaps_a_create(command):
    assert pr_count(command) == UNBOUNDED


@pytest.mark.parametrize(
    "command",
    [
        'gh pr create --title t --body "intro\nsee gh api docs\nend"',
        'gh pr create --title t --body "intro\nrun gh pr view 5 first\nend"',
        "gh pr create --title t --body 'intro\nsee gh search docs\nend'",
        'gh pr create --title t --body "a\n# gh api heading\nb"',
        'git push -q\ngh pr create --title t --body "a\nsee gh api docs\nb" && echo done',
    ],
)
def test_a_quoted_body_line_that_names_another_gh_command_is_not_a_command_line(command):
    """Round-5 finding 3: the second line of a multi-line `--body` was read as a command line naming `gh api`."""
    assert pr_count(command) == 1


def test_a_comment_cuts_at_the_end_of_its_own_line_inside_a_joined_body():
    command = 'gh pr create --title t --body "a\nb" # tail "quote\ngh pr view 5'
    assert pr_count(command) == 0
    assert pr_count('gh pr create --title t --body "a\nb" # tail\nls') == 1
