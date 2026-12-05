"""Find the real `git commit`, `git push`, `gh pr create` and `borg chores run` invocations in a Bash command.

Pure: a string in, a list of `Invocation` out. The callers are hooks that must fail open, so anything this module cannot
tokenise yields no invocations and never raises.

It tokenises (shlex) and walks the words of each simple command; it never searches the raw text. That is what keeps a
command that only MENTIONS the words (`grep "git commit" f`, `gh pr comment --body "... git push ..."`, a heredoc
body, `git log --grep commit`) from being reported, and what finds `git -C <p> commit`, which a `git commit` glob
cannot.
"""

from __future__ import annotations

import re

# JUSTIFICATION: shlex is a pure text lexer, no I/O; hand-rolled quoting rules would be the worse parser
import shlex  # pylint: disable=clean-arch-resources
from pathlib import PurePosixPath
from typing import NamedTuple

COMMIT = "commit"
PUSH = "push"
PR_CREATE = "pr-create"
CHORES_RUN = "chores-run"

MAX_DEPTH = 3

_OPERATORS = set(";&|()\n")
_SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}
_ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
# Words that precede the real command and change nothing about which command runs.
_PREFIX = {
    "command",
    "env",
    "exec",
    "time",
    "nohup",
    "{",
    "}",
    "!",
    "then",
    "do",
    "else",
    "elif",
    "if",
    "while",
    "until",
}
# `git` options that take a separate value (the `--opt=value` forms are one token and need no entry).
_GIT_VALUE_OPTS = {"-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--super-prefix"}
_HEREDOC = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")


class Invocation(NamedTuple):
    """One real invocation: its `kind` and the directory it targets, or None when the command names none."""

    kind: str
    directory: str | None


def parse_commands(command: str) -> list[Invocation]:
    """Return every real commit, push, pr-create and chores-run invocation in `command`, in order."""
    if not isinstance(command, str) or not command.strip():
        return []
    try:
        return _parse(command, 0)
    # JUSTIFICATION: the callers fail open; a parser defect must read as "nothing found"
    except Exception:  # pylint: disable=broad-exception-caught  # noqa: BLE001
        return []


def _strip_heredocs(command: str) -> str:
    """Drop heredoc bodies: they are data, and a body that quotes a command must not be reported."""
    out: list[str] = []
    lines = command.split("\n")
    i = 0
    while i < len(lines):
        out.append(lines[i])
        for m in _HEREDOC.finditer(lines[i]):
            j = i + 1
            while j < len(lines) and lines[j].strip() != m.group(2):
                j += 1
            i = j
        i += 1
    return "\n".join(out)


def _tokens(command: str) -> list[str] | None:
    try:
        lex = shlex.shlex(command, posix=True, punctuation_chars=";&|()\n")
        lex.whitespace = " \t\r"
        lex.whitespace_split = True
        return list(lex)
    except ValueError:
        return None


def _segments(tokens: list[str]) -> list[list[str]]:
    segs: list[list[str]] = []
    cur: list[str] = []
    for tok in tokens:
        if tok and set(tok) <= _OPERATORS:
            if cur:
                segs.append(cur)
            cur = []
        elif tok:
            cur.append(tok)
    if cur:
        segs.append(cur)
    return segs


def _parse(command: str, depth: int) -> list[Invocation]:
    tokens = _tokens(_strip_heredocs(command))
    if tokens is None:
        return []
    found: list[Invocation] = []
    cwd: str | None = None
    for words in _segments(tokens):
        cwd = _segment(words, cwd, found, depth)
    return found


def _join(base: str | None, path: str) -> str:
    return path if base is None or path.startswith("/") else str(PurePosixPath(base) / path)


def _segment(words: list[str], cwd: str | None, found: list[Invocation], depth: int) -> str | None:
    """Classify one simple command. Returns the directory later segments of the chain run in."""
    while words and (_ASSIGN.match(words[0]) or words[0] in _PREFIX):
        words = words[1:]
    if not words:
        return cwd
    head = PurePosixPath(words[0]).name
    if head == "cd" and len(words) > 1 and words[1] != "-":
        return _join(cwd, words[1])
    if head == "run-in" and len(words) > 2:
        _segment(words[2:], _join(cwd, words[1]), found, depth)
    elif head == "git":
        _git(words[1:], cwd, found)
    elif head == "gh":
        _gh(words[1:], found)
    elif _is_chores_run(head, words):
        found.append(Invocation(CHORES_RUN, cwd))
    elif head in _SHELLS and depth < MAX_DEPTH:
        script = _shell_script(words[1:])
        if script is not None:
            found.extend(_inner(script, cwd, depth + 1))
    return cwd


def _is_chores_run(head: str, words: list[str]) -> bool:
    if head in ("borg", "borg.zsh"):
        return words[1:3] == ["chores", "run"]
    return head.startswith("python") and words[1:4] == ["-m", "borg_core.chores.cli", "run"]


def _inner(script: str, cwd: str | None, depth: int) -> list[Invocation]:
    return [Invocation(kind, d if d is not None else cwd) for kind, d in _parse(script, depth)]


def _shell_script(args: list[str]) -> str | None:
    """The script of `bash -c '<script>'`, also `-lc` and `-ec`. None when the shell runs something else."""
    for i, arg in enumerate(args):
        if arg.startswith("--") or not arg.startswith("-"):
            return None
        if "c" in arg[1:]:
            return args[i + 1] if i + 1 < len(args) else None
    return None


def _git(args: list[str], cwd: str | None, found: list[Invocation]) -> None:
    directory = cwd
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "-C" and i + 1 < len(args):
            directory = _join(directory, args[i + 1])
            i += 2
        elif arg in _GIT_VALUE_OPTS:
            i += 2
        elif arg.startswith("-"):
            i += 1
        else:
            break
    if i >= len(args):
        return
    sub, rest = args[i], args[i + 1 :]
    # JUSTIFICATION: two flat branches, one per git subcommand; a table would hide the dry-run rule
    if sub == "commit" and "--dry-run" not in rest:  # pylint: disable=clean-arch-delegation
        found.append(Invocation(COMMIT, directory))
    elif sub == "push" and not _is_dry_push(rest):
        found.append(Invocation(PUSH, directory))


def _is_dry_push(rest: list[str]) -> bool:
    for arg in rest:
        if arg == "--":
            return False
        if arg == "--dry-run" or (re.fullmatch(r"-[A-Za-z]+", arg) is not None and "n" in arg[1:]):
            return True
    return False


def _gh(args: list[str], found: list[Invocation]) -> None:
    positional = [a for a in args if not a.startswith("-")]
    # `-R owner/repo` puts a non-flag word between the flag and the subcommand when it leads; drop its value.
    if args[:1] in (["-R"], ["--repo"]) and len(args) > 1:
        positional = [a for a in args[2:] if not a.startswith("-")]
    if positional[:2] == ["pr", "create"] and "--dry-run" not in args:
        found.append(Invocation(PR_CREATE, None))
