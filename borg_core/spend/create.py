"""Did a Bash command run `gh pr create`? Read with stdlib shlex; no quote or heredoc state of our own. Pure."""

from __future__ import annotations

import re
import shlex

# Characters shlex hands back as tokens of their own: the shell's separators and redirections. Each ends a command;
# after `<<` or `>` comes a word, not a command, which is harmless here.
_PUNCTUATION = ";&|()<>"
_CREATE = ("create", "new")
_FIELD_FLAGS = ("-f", "-F", "--field", "--raw-field")
# When shlex cannot read a line (a quote opened on it and closed on a later line) there are no tokens to look at.
_RAW = re.compile(r"\bgh\b[^\n]*\bpr\s+(?:create|new)\b")


def _words(command: str) -> list[str]:
    lex = shlex.shlex(command, posix=True, punctuation_chars=_PUNCTUATION)
    lex.whitespace_split = True
    return list(lex)


def _posts_pull(words: list[str]) -> bool:
    """`gh api` words that POST to a `.../pulls` path: an explicit POST, or fields with no method (gh then POSTs)."""
    flags = [word.upper() for before, word in zip(words, words[1:]) if before in ("-X", "--method")]
    flags += [word.split("=", 1)[1].upper() for word in words if word.startswith("--method=")]
    fields = any(word in _FIELD_FLAGS for word in words)
    return (
        "api" in words
        and any(word.rstrip("/").endswith("/pulls") for word in words)
        and ("POST" in flags or (not flags and fields))
    )


def _is_create(run: list[str]) -> bool:
    """`gh` then `pr create` or `pr new`, or `api` POSTing to `.../pulls`, all words of one command."""
    gh = [i for i, word in enumerate(run) if word.strip("`").rsplit("/", 1)[-1] == "gh"]
    if not gh:
        return False
    after = run[gh[0] + 1 :]
    return _posts_pull(after) or any(after[i] == "pr" and after[i + 1] in _CREATE for i in range(len(after) - 1))


def _commands(words: list[str]) -> list[list[str]]:
    """The words split at the separators shlex returns as tokens (`;`, `&&`, `||`, `|`, `&`, `(`, `)`)."""
    runs: list[list[str]] = [[]]
    for word in words:
        if word and all(char in _PUNCTUATION for char in word):
            runs.append([])
        else:
            runs[-1].append(word)
    return runs


def _line_opens_pr(line: str) -> bool:
    try:
        runs = _commands(_words(line))
    except ValueError:
        return bool(_RAW.search(line))
    for run in runs:
        if _is_create(run):
            return True
        # `bash -c 'gh pr create'`, `eval "..."`: the string after `-c` (also `-ec`, `-lc`) or `eval` is a command.
        for flag, text in zip(run, run[1:]):
            shell_flag = flag.startswith("-") and not flag.startswith("--") and flag.endswith("c")
            if (shell_flag or flag == "eval") and opens_pr(text):
                return True
        # `x="$(gh pr create)"`: inside double quotes shlex keeps the substitution in one word; read what is in it.
        if any(opens_pr(word.split("$(", 1)[1]) for word in run if "$(" in word):
            return True
    return False


def opens_pr(command: str) -> bool:
    """True when a line of `command` runs `gh pr create` or `gh pr new`: in a chain, `$(...)` or a `-c` string.

    Each line is read on its own, so a quote a heredoc body leaves open cannot swallow the lines after it. A line
    shlex cannot read (a quote opened on it and closed on a later line) falls back to `gh` and `pr create` as words.
    The caller still needs a PR URL in the result, so a mention of the words alone opens nothing.
    """
    return any(_line_opens_pr(line) for line in command.splitlines())
