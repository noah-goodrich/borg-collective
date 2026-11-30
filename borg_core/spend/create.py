"""Did a Bash command run `gh pr create`, and how many PRs can it have printed? Read with stdlib shlex. Pure."""

from __future__ import annotations

import re
import shlex
from dataclasses import dataclass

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
# A `#` right after one of these (or at the start of the text) begins a bash comment; `fix#563` does not.
_WORD_START = frozenset(" \t\r\n;&|()<>")
# A create that may run more than once: a loop (`for`/`while`/`until`/`select` ... `do`), a function, `xargs`,
# `parallel`, `find -exec`. Read from the command words of the parsed call, never from prose.
_LOOP_HEADS = frozenset({"for", "while", "until", "select"})
_FAN_OUT = frozenset({"xargs", "parallel"})
_FIND_RUNS = frozenset({"-exec", "-execdir", "-ok", "-okdir"})
_ASSIGNMENT = re.compile(r"\w+=")
# When shlex cannot read a line (a quote opened on it and never closed) there are no tokens to look at, so the line is
# searched for the same words, each held to where a command begins: the line start, or after `;`, `&`, `|`, `(`, a
# backtick or `$(`. A word in the create's own arguments (`--title "Fix api retry"`) never begins a command.
_RAW = re.compile(r"\bgh\b[^\n]*\bpr\s+(?:create|new)\b")
_START = r"(?:^|[;&|(`]|\$\()\s*"
_RAW_GH = _START + r"(?:\S*/)?gh\s+(?:(?:-R|--repo)[ =]\S+\s+)*"
_RAW_PRINT = re.compile(_RAW_GH + r"(?:pr\s+(?:view|edit|list|status)|api|search)\b", re.MULTILINE)
_RAW_HEAD = re.compile(_START + r"(?:for|while|until|select)\s", re.MULTILINE)
_RAW_DO = re.compile(_START + r"do\b", re.MULTILINE)
_RAW_FAN = re.compile(
    _START
    + r"(?:\S*/)?(?:xargs|parallel)\b|\(\)\s*\{|"
    + _START
    + r"function\s+\w+|"
    + _START
    + r"find\s[^\n;&|]*\s-exec",
    re.MULTILINE,
)
# What `pr_count` returns for a create that may repeat: every PR URL its output holds counts.
UNBOUNDED = 1 << 20


@dataclass(frozen=True)
class _Seen:
    """What a scan found: creates, other URL printers, and the words that let a create repeat."""

    creates: int = 0
    prints: int = 0
    head: bool = False
    do: bool = False
    fan: bool = False

    @property
    def repeats(self) -> bool:
        """A loop (its head and its `do`), a function, `xargs`, `parallel` or `find -exec` was seen."""
        return self.fan or (self.head and self.do)


def _merge(*scans: _Seen) -> _Seen:
    """The scans together: counts added, repeat words any-of."""
    return _Seen(
        sum(scan.creates for scan in scans),
        sum(scan.prints for scan in scans),
        any(scan.head for scan in scans),
        any(scan.do for scan in scans),
        any(scan.fan for scan in scans),
    )


def _words(command: str) -> list[str]:
    lex = shlex.shlex(command, posix=True, punctuation_chars=_PUNCTUATION)
    lex.whitespace_split = True
    lex.commenters = ""
    return list(lex)


def _uncomment(text: str) -> tuple[str, bool]:
    """`text` without its bash comments, and whether a quote is still open at its end; one pass, quotes as shlex has.

    A `#` begins a comment at the start of a word outside quotes and runs to the end of its line. A quote that opens
    inside a comment never opens.
    """
    kept: list[str] = []
    quote = ""
    idx, size = 0, len(text)
    while idx < size:
        char = text[idx]
        escapes = (not quote and char == "\\") or (
            quote == '"' and char == "\\" and text[idx + 1 : idx + 2] in ('"', "\\")
        )
        if escapes and idx + 1 < size:
            kept.append(char)
            idx += 1
            char = text[idx]
        elif quote:
            quote = "" if char == quote else quote
        elif char in "'\"":
            quote = char
        elif char == "#" and (idx == 0 or text[idx - 1] in _WORD_START):
            end = text.find("\n", idx)
            idx = size if end < 0 else end
            continue
        kept.append(char)
        idx += 1
    return "".join(kept), bool(quote)


def _logical_lines(text: str) -> list[str]:
    """The lines of `text`; a `gh` line that opens a quote is joined with the lines up to the one that closes it.

    A multi-line `--body "..."` is one command line, not several. A quote that never closes (a heredoc body's
    apostrophe, a truncated command) leaves the lines apart, so one stray quote cannot swallow the commands after it.
    """
    lines = text.splitlines()
    out: list[str] = []
    idx = 0
    while idx < len(lines):
        end = idx
        if "gh" in lines[idx] and _uncomment(lines[idx])[1]:
            joined = ((j, "\n".join(lines[idx : j + 1])) for j in range(idx + 1, len(lines)))
            end = next((j for j, text_to_j in joined if not _uncomment(text_to_j)[1]), idx)
        out.append("\n".join(lines[idx : end + 1]))
        idx = end + 1
    return out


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


def _base(word: str) -> str:
    return word.rsplit("/", 1)[-1]


def _gh_index(run: list[str]) -> int | None:
    """Where the first `gh` word of one command sits, None when it has none."""
    return next((i for i, word in enumerate(run) if _base(word) == "gh"), None)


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


def _loop_words(run: list[str], gh: int | None) -> _Seen:
    """The repeat words one command starts with: a loop head or `do` as its command word, `xargs` before its `gh`."""
    first = next((word for word in run if not _ASSIGNMENT.match(word)), "")
    lead = run[:gh] if gh is not None else run[:1]
    return _Seen(
        head=first in _LOOP_HEADS,
        do=first == "do",
        fan=first == "function"
        or any(_base(word) in _FAN_OUT for word in lead)
        or (_base(first) == "find" and bool(_FIND_RUNS & set(run))),
    )


def _scan_run(run: list[str]) -> _Seen:
    """What one command holds, counting what `-c`, `eval` and `$(...)` strings hold."""
    gh = _gh_index(run)
    seen = _loop_words(run, gh)
    args = None if gh is None else run[gh + 1 :]
    if args is not None:
        if _posts_pull(args) or _after_pr(args, _CREATE):
            seen = _merge(seen, _Seen(creates=1))
        elif "api" in args or "search" in args or _after_pr(args, _PRINTS):
            seen = _merge(seen, _Seen(prints=1))
    # `bash -c 'gh pr create'`, `eval "..."`: the string after `-c` (only once a shell is named) or `eval` is a command.
    shell = next((i for i, word in enumerate(run) if _base(word) in _SHELLS), None)
    texts = {
        i + 1
        for i, word in enumerate(run[:-1])
        if word == "eval" or (shell is not None and i > shell and _shell_flag(word))
    }
    # `x="$(gh pr create)"`: inside double quotes shlex keeps the substitution in one word; read what is in it.
    inner = [run[i] for i in sorted(texts)]
    inner += [word.split("$(", 1)[1] for i, word in enumerate(run) if i not in texts and "$(" in word]
    for text in inner:
        seen = _merge(seen, _scan(text))
    return seen


def _scan_raw(line: str) -> _Seen:
    """A line shlex cannot read: the same words, found where a command begins."""
    return _Seen(
        creates=int(bool(_RAW.search(line))),
        prints=int(bool(_RAW_PRINT.search(line))),
        head=bool(_RAW_HEAD.search(line)),
        do=bool(_RAW_DO.search(line)),
        fan=bool(_RAW_FAN.search(line)),
    )


def _scan_line(line: str) -> _Seen:
    line = _backticks(_uncomment(line)[0])
    try:
        words = _words(line)
    except ValueError:
        return _scan_raw(line)
    seen = _Seen(fan=any(left == "()" and right == "{" for left, right in zip(words, words[1:])))
    for run in _commands(words):
        seen = _merge(seen, _scan_run(run))
    return seen


def _scan(command: str) -> _Seen:
    """What a command holds. A `\\` continuation is joined, and so is a line that opens a quote on a `gh` command."""
    text = command.replace("\\\r\n", "").replace("\\\n", "")
    seen = _Seen()
    if "gh" not in text:
        return seen
    for line in _logical_lines(text):
        seen = _merge(seen, _scan_line(line))
    return seen


def pr_count(command: str) -> int:
    """How many PR URLs the call's result may count: one per create, any number for a create that may repeat.

    A create is a `gh pr create`, `gh pr new` or `gh api` POST to `.../pulls` that shlex reads as a command. Each line
    is read on its own (a `--body "..."` that spans lines is one line), so a quote a heredoc body leaves open cannot
    swallow the lines after it. A line shlex cannot read falls back to the same words where a command begins.

    0 when no create is found, or when another command in the call prints a PR URL too (`gh pr view`, `gh pr edit`,
    `gh api`): its line cannot be told from the create's, so the call counts nothing. That undercounts; `--cross-check`
    lists the PR.
    """
    seen = _scan(command)
    if seen.prints or not seen.creates:
        return 0
    return UNBOUNDED if seen.repeats else seen.creates
