"""Does a Bash command open a pull request? A quote-aware read of each invocation, never an execution. Pure.

A command is split into invocations on unquoted `;`, `&&`, `||`, `|`, `&`, `(`, `)` and newlines. Each invocation loses
its leading keywords and wrappers (`VAR=x`, `env`, `timeout 60`, `sudo`, `run-in <dir>`), and what is left is judged on
its own: `gh pr create`, or a `gh api` POST to `.../pulls` by that invocation's own flags. `bash -c '<script>'` and a
heredoc that feeds a shell are read the same way; any other heredoc body is data and is dropped.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

MAX_DEPTH = 4
_ASSIGN = re.compile(r"[A-Za-z_]\w*=")
_PULLS = re.compile(r"/pulls(?![\w/])")
_DASH_C = re.compile(r"-[A-Za-z]*c[A-Za-z]*")
_KEYWORDS = frozenset({"then", "do", "else", "elif", "if", "while", "until", "!", "{", "}", "time", "nohup", "command"})
_SHELLS = frozenset({"bash", "sh", "zsh"})
_FIELD_FLAGS = frozenset({"-f", "-F", "--field", "--raw-field", "--input"})
_METHOD_FLAGS = frozenset({"-X", "--method"})
_VALUE_FLAGS = _FIELD_FLAGS | _METHOD_FLAGS | frozenset(
    {"-H", "--header", "-q", "--jq", "-t", "--template", "--hostname", "--cache", "-p", "--preview", "-R", "--repo"}
)  # fmt: skip


@dataclass
class _Call:
    """One invocation: its unquoted words, and the heredoc bodies fed to it."""

    words: list[str] = field(default_factory=list)
    docs: list[str] = field(default_factory=list)


# JUSTIFICATION: a one-shot scanner; `scan` is its whole interface and the rest is its cursor
class _Scanner:  # pylint: disable=too-few-public-methods
    """Walks the text once, quote by quote, and cuts it into invocations."""

    def __init__(self, text: str) -> None:
        self.text = text
        self.pos = 0
        self.calls = [_Call()]
        self.word: list[str] | None = None  # None: between words
        self.doc_strip: bool | None = None  # set right after `<<`: the next word is the delimiter
        self.pending: list[tuple[_Call, str, bool]] = []

    def scan(self) -> list[_Call]:
        """Every invocation in the text."""
        handlers = {
            "'": self._single, '"': self._double, "\\": self._escape, "\n": self._newline, " ": self._blank,
            "\t": self._blank, ";": self._cut, "(": self._cut, ")": self._cut, "|": self._pipe, "&": self._ampersand,
            "<": self._angle, "#": self._hash,
        }  # fmt: skip
        while self.pos < len(self.text):
            handlers.get(self.text[self.pos], self._plain)()
        self._end_word()
        return self.calls

    def _plain(self) -> None:
        self._add(self.text[self.pos])
        self.pos += 1

    def _blank(self) -> None:
        self._end_word()
        self.pos += 1

    def _pipe(self) -> None:
        self._cut(2 if self.text.startswith("||", self.pos) else 1)

    def _angle(self) -> None:
        if self.text.startswith("<<", self.pos) and not self.text.startswith("<<<", self.pos):
            self._heredoc_mark()
        else:
            self._plain()

    def _hash(self) -> None:
        if self.word is None:
            self._comment()
        else:
            self._plain()

    def _add(self, text: str) -> None:
        if self.word is None:
            self.word = []
        self.word.append(text)

    def _end_word(self) -> None:
        if self.word is None:
            return
        word, self.word = "".join(self.word), None
        if self.doc_strip is not None:
            self.pending.append((self.calls[-1], word, self.doc_strip))
            self.doc_strip = None
        else:
            self.calls[-1].words.append(word)

    def _cut(self, width: int = 1) -> None:
        self._end_word()
        self.calls.append(_Call())
        self.pos += width

    def _ampersand(self) -> None:
        # `2>&1`, `>&2` and `&>file` are redirections: part of the word, not a command separator.
        prev = self.text[self.pos - 1] if self.pos else ""
        if prev in "<>" or self.text.startswith("&>", self.pos):
            self._add("&")
            self.pos += 1
        else:
            self._cut(2 if self.text.startswith("&&", self.pos) else 1)

    def _single(self) -> None:
        close = self.text.find("'", self.pos + 1)
        stop = len(self.text) if close < 0 else close
        self._add(self.text[self.pos + 1 : stop])
        self.pos = stop + 1

    def _double(self) -> None:
        self._add("")
        self.pos += 1
        while self.pos < len(self.text) and self.text[self.pos] != '"':
            if self.text[self.pos] == "\\" and self.text[self.pos + 1 : self.pos + 2] in ('"', "\\", "$", "`"):
                self.pos += 1
            self._add(self.text[self.pos])
            self.pos += 1
        self.pos += 1

    def _escape(self) -> None:
        nxt = self.text[self.pos + 1 : self.pos + 2]
        if nxt != "\n":  # a backslash-newline continues the line
            self._add(nxt)
        self.pos += 2

    def _comment(self) -> None:
        end = self.text.find("\n", self.pos)
        self.pos = len(self.text) if end < 0 else end

    def _heredoc_mark(self) -> None:
        self._end_word()
        self.pos += 2
        self.doc_strip = self.text.startswith("-", self.pos)
        self.pos += 1 if self.doc_strip else 0

    def _newline(self) -> None:
        self._end_word()
        self.pos += 1
        for call, delimiter, strip in self.pending:
            self._read_doc(call, delimiter, strip)
        self.pending = []
        self.calls.append(_Call())

    def _read_doc(self, call: _Call, delimiter: str, strip: bool) -> None:
        lines: list[str] = []
        while self.pos < len(self.text):
            end = self.text.find("\n", self.pos)
            end = len(self.text) if end < 0 else end
            line = self.text[self.pos : end]
            self.pos = end + 1
            if (line.lstrip("\t") if strip else line).rstrip() == delimiter:
                break
            lines.append(line)
        call.docs.append("\n".join(lines))


def _base(word: str) -> str:
    return word.rsplit("/", 1)[-1]


def _command(words: list[str]) -> list[str]:
    """The invocation's real command and arguments, past keywords and wrappers."""
    i = 0
    while i < len(words):
        name = _base(words[i])
        if name in _KEYWORDS or _ASSIGN.match(words[i]):
            i += 1
        elif name in ("env", "sudo"):
            i += 1
            while i < len(words) and (words[i].startswith("-") or _ASSIGN.match(words[i])):
                i += 1
        elif name == "timeout":
            i += 1
            while i < len(words) and words[i].startswith("-"):
                i += 1
            i += 1  # the duration
        elif name == "run-in":
            i += 2  # the directory
        else:
            break
    return words[i:]


def _split_flag(arg: str) -> tuple[str, str]:
    """A flag and its attached value: `--method=POST` and `-XPOST` both give the value `POST`."""
    if arg.startswith("--"):
        name, _, value = arg.partition("=")
        return name, value
    return arg[:2], arg[2:]


def _api_creates_pr(args: list[str]) -> bool:
    """`gh api` args (after `api`): a POST to `.../pulls`, by this invocation's own flags only."""
    method, has_field, endpoint, i = "", False, "", 0
    while i < len(args):
        arg, i = args[i], i + 1
        if not arg.startswith("-"):
            endpoint = endpoint or arg
            continue
        name, value = _split_flag(arg)
        if name not in _VALUE_FLAGS:
            continue
        if not value and i < len(args):
            value, i = args[i], i + 1
        if name in _METHOD_FLAGS:
            method = value
        elif name in _FIELD_FLAGS:
            has_field = True
    post = method.upper() == "POST" if method else has_field
    return post and bool(_PULLS.search(endpoint))


def _gh_creates_pr(args: list[str]) -> bool:
    if args[:2] == ["pr", "create"]:
        return True
    return args[:1] == ["api"] and _api_creates_pr(args[1:])


def _dash_c(args: list[str]) -> str | None:
    """The script of `bash -c '<script>'` (also `-lc`, `-ec`), None when the shell is not given one."""
    for idx, arg in enumerate(args):
        if not arg.startswith("-"):
            return None
        if _DASH_C.fullmatch(arg):
            return args[idx + 1] if idx + 1 < len(args) else None
    return None


def _call_creates_pr(call: _Call, depth: int) -> bool:
    argv = _command(call.words)
    if not argv:
        return False
    name = _base(argv[0])
    if name == "gh":
        return _gh_creates_pr(argv[1:])
    if name in _SHELLS:
        script = _dash_c(argv[1:])
        if script is not None:
            return _creates_pr(script, depth + 1)
    if name in _SHELLS or name == "ssh":  # a heredoc feeds this shell; for any other command it is data
        return any(_creates_pr(doc, depth + 1) for doc in call.docs)
    return False


def _creates_pr(text: str, depth: int) -> bool:
    if depth > MAX_DEPTH:
        return False
    return any(_call_creates_pr(call, depth) for call in _Scanner(text).scan())


def makes_pr(command: str) -> bool:
    """True when a Bash command creates a pull request: `gh pr create` or a `gh api` POST to .../pulls."""
    return _creates_pr(command, 0)
