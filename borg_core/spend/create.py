"""Did a Bash command run `gh pr create`, and how many PRs can it have printed? Read with stdlib shlex. Pure."""

from __future__ import annotations

import re
import shlex

# Characters shlex hands back as tokens of their own: the shell's separators and redirections. Each ends a command;
# after `<<` or `>` comes a word, not a command, which is harmless here.
_PUNCTUATION = ";&|()<>"
_CREATE = ("create", "new")
# `gh pr` subcommands that print a PR's URL on a line of their own, so their output looks like a create's.
_PRINTS = ("view", "edit", "list", "status")
# `gh api` adds a body (and so POSTs, unless a method says otherwise) with these; `--input` is the request body file.
# `gh api --help` says "POST if any parameters were added" and does not name `--input`; gh sends it as POST, so it is.
_BODY_FLAGS = ("-f", "-F", "--field", "--raw-field", "--input")
_BODY_PREFIXES = ("--field=", "--raw-field=", "--input=")
_SHELLS = frozenset({"bash", "sh", "zsh"})
# A `#` that begins a word (after a space or an operator) starts a bash comment; `fix#563` does not.
_COMMENT = re.compile(r"(?:^|(?<=[\s;&|()<>]))#")
# A create that may run more than once: a loop body, a function, `xargs`, `parallel`, `find -exec`.
_REPEAT = re.compile(r"(?:^|[\s;&|(])(?:do|xargs|parallel)(?:[\s;&|)]|$)|\(\)\s*\{|-exec\b")
# When shlex cannot read a line (a quote opened on it and closed on a later line) there are no tokens to look at.
_RAW = re.compile(r"\bgh\b[^\n]*\bpr\s+(?:create|new)\b")
_RAW_PRINT = re.compile(r"\bgh\b[^\n]*\b(?:pr\s+(?:view|edit|list|status)|api|search)\b")
# What `pr_count` returns for a create that may repeat: every PR URL its output holds counts.
UNBOUNDED = 1 << 20


def _words(command: str) -> list[str]:
    lex = shlex.shlex(command, posix=True, punctuation_chars=_PUNCTUATION)
    lex.whitespace_split = True
    lex.commenters = ""
    return list(lex)


def _uncomment(line: str) -> str:
    """The line up to a bash comment: a `#` that begins a word outside quotes (shlex says whether a quote is open)."""
    if "#" not in line:
        return line
    for match in _COMMENT.finditer(line):
        try:
            _words(line[: match.start()])
        except ValueError:
            continue
        return line[: match.start()]
    return line


def _backticks(line: str) -> str:
    """Backtick pairs as `$(...)`, so one rule reads both. An unpaired backtick leaves the line as it is."""
    parts = line.replace("\\`", "").split("`")
    if len(parts) % 2 == 0:
        return line
    return parts[0] + "".join(("$(" if idx % 2 else ")") + part for idx, part in enumerate(parts[1:], 1))


def _method(args: list[str]) -> str | None:
    """The method `gh api` was given (the last flag wins), upper-cased; None when it was not given."""
    method = None
    for idx, word in enumerate(args):
        if word in ("-X", "--method") and idx + 1 < len(args):
            method = args[idx + 1]
        elif word.startswith("--method="):
            method = word.split("=", 1)[1]
        elif word.startswith("-X") and len(word) > 2:
            method = word[2:].lstrip("=")
    return method.upper() if method else None


def _has_body(args: list[str]) -> bool:
    return any(
        word in _BODY_FLAGS or word.startswith(_BODY_PREFIXES) or (word[:2] in ("-f", "-F") and "=" in word)
        for word in args
    )


def _posts_pull(args: list[str]) -> bool:
    """`gh api` words that POST to a `.../pulls` path: an explicit POST, or a body with no method (gh then POSTs)."""
    method = _method(args)
    return (
        "api" in args
        and any(word.rstrip("/").endswith("/pulls") for word in args)
        and (method == "POST" or (method is None and _has_body(args)))
    )


def _after_pr(args: list[str], names: tuple[str, ...]) -> bool:
    return any(args[i] == "pr" and args[i + 1] in names for i in range(len(args) - 1))


def _gh_args(run: list[str]) -> list[str] | None:
    """The words after the first `gh` of one command, None when it has no `gh`."""
    gh = [i for i, word in enumerate(run) if word.rsplit("/", 1)[-1] == "gh"]
    return run[gh[0] + 1 :] if gh else None


def _commands(words: list[str]) -> list[list[str]]:
    """The words split at the separators shlex returns as tokens (`;`, `&&`, `||`, `|`, `&`, `(`, `)`)."""
    runs: list[list[str]] = [[]]
    for word in words:
        if word and all(char in _PUNCTUATION for char in word):
            runs.append([])
        else:
            runs[-1].append(word)
    return runs


def _shell_flag(word: str) -> bool:
    """`-c`, also `-ec` and `-lc`: a short-flag group ending in `c`."""
    return word.startswith("-") and not word.startswith("--") and word.endswith("c")


def _scan_run(run: list[str]) -> tuple[int, int]:
    """(creates, URL printers) in one command, counting what `-c`, `eval` and `$(...)` strings hold."""
    args = _gh_args(run)
    creates = prints = 0
    if args is not None:
        if _posts_pull(args) or _after_pr(args, _CREATE):
            creates = 1
        elif "api" in args or "search" in args or _after_pr(args, _PRINTS):
            prints = 1
    # `bash -c 'gh pr create'`, `eval "..."`: the string after `-c` (only once a shell is named) or `eval` is a command.
    shell = next((i for i, word in enumerate(run) if word.rsplit("/", 1)[-1] in _SHELLS), None)
    texts = {
        i + 1
        for i, word in enumerate(run[:-1])
        if word == "eval" or (shell is not None and i > shell and _shell_flag(word))
    }
    # `x="$(gh pr create)"`: inside double quotes shlex keeps the substitution in one word; read what is in it.
    inner = [run[i] for i in sorted(texts)]
    inner += [word.split("$(", 1)[1] for i, word in enumerate(run) if i not in texts and "$(" in word]
    for text in inner:
        made, shown = _scan(text)
        creates, prints = creates + made, prints + shown
    return creates, prints


def _scan_line(line: str) -> tuple[int, int]:
    line = _backticks(_uncomment(line))
    try:
        runs = _commands(_words(line))
    except ValueError:
        return int(bool(_RAW.search(line))), int(bool(_RAW_PRINT.search(line)))
    scans = [_scan_run(run) for run in runs]
    return sum(made for made, _ in scans), sum(shown for _, shown in scans)


def _scan(command: str) -> tuple[int, int]:
    """(creates, other commands that print a PR URL) in a command; each line is read on its own."""
    text = command.replace("\\\r\n", "").replace("\\\n", "")
    if "gh" not in text:
        return 0, 0
    # JUSTIFICATION: stdlib str method on the joined text
    scans = [_scan_line(line) for line in text.splitlines()]  # pylint: disable=clean-arch-demeter
    return sum(made for made, _ in scans), sum(shown for _, shown in scans)


def opens_pr(command: str) -> bool:
    """True when a line of `command` runs `gh pr create`, `gh pr new` or a `gh api` POST to `.../pulls`.

    Each line is read on its own, so a quote a heredoc body leaves open cannot swallow the lines after it. A line
    shlex cannot read (a quote opened on it and closed on a later line) falls back to `gh` and `pr create` as words.
    The caller still needs a PR URL in the result, so a mention of the words alone opens nothing.
    """
    return _scan(command)[0] > 0


def pr_count(command: str) -> int:
    """How many PR URLs the call's result may count: one per create, any number for a create that may repeat.

    0 when another command in the call prints a PR URL too (`gh pr view`, `gh pr edit`, `gh api`): its line cannot be
    told from the create's, so the call counts nothing. That undercounts; `--cross-check` lists the PR.
    """
    creates, prints = _scan(command)
    if prints or not creates:
        return 0
    return UNBOUNDED if _REPEAT.search(command) else creates
