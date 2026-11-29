"""Does a Bash command open a pull request? A quote-aware read of each invocation, never an execution. Pure.

A command is split into invocations on unquoted `;`, `&&`, `||`, `|`, `&`, `(`, `)` and newlines. Each invocation loses
its leading keywords and wrappers (`VAR=x`, `env`, `timeout 60`, `sudo -u bot`, `nice -n 5`, `xargs`, `exec`,
`run-in <dir>`), and what is left is judged on its own: `gh pr create` (or its alias `gh pr new`), or a `gh api` POST to
`.../pulls` by that invocation's own flags. What a shell would run is read the same way: `bash -c '<script>'` (past
`-o name`, `-ec`), `eval`, `ssh host '<cmd>'`, a here-string or heredoc that feeds a shell (also through a pipe), and
every `$(...)` or backtick substitution. Any other heredoc body is data and is dropped.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

MAX_DEPTH = 6
_ASSIGN = re.compile(r"[A-Za-z_]\w*=")
_PULLS = re.compile(r"/pulls(?![\w/])")
_GH_WORD = re.compile(r"(?<![\w-])gh(?![\w-])")
_PR_CREATE_WORDS = re.compile(r"(?<![\w-])pr\s+(?:create|new)(?![\w-])")
_KEYWORDS = frozenset({"then", "do", "else", "elif", "if", "while", "until", "!", "{", "}", "time", "nohup", "command"})
_SHELLS = frozenset({"bash", "sh", "zsh", "dash", "ksh"})
_FIELD_FLAGS = frozenset({"-f", "-F", "--field", "--raw-field", "--input"})
_METHOD_FLAGS = frozenset({"-X", "--method"})
_VALUE_FLAGS = _FIELD_FLAGS | _METHOD_FLAGS | frozenset(
    {"-H", "--header", "-q", "--jq", "-t", "--template", "--hostname", "--cache", "-p", "--preview", "-R", "--repo"}
)  # fmt: skip
_GH_GLOBAL_VALUE_FLAGS = frozenset({"-R", "--repo", "--hostname"})
_SSH_VALUE_SHORT = "bcDEeFIiJLlmOopQRSWw"
# wrapper -> (short flags that take a value, long flags that take a value, positionals to skip after the flags)
_WRAPPERS: dict[str, tuple[str, frozenset[str], int]] = {
    "env": ("uCSP", frozenset({"--unset", "--chdir", "--split-string", "--path"}), 0),
    "sudo": (
        "ughpCDrtTUR",
        frozenset(
            {
                "--user",
                "--group",
                "--host",
                "--prompt",
                "--close-from",
                "--chdir",
                "--role",
                "--type",
                "--command-timeout",
                "--other-user",
                "--chroot",
            }
        ),
        0,
    ),  # fmt: skip
    "doas": ("uC", frozenset(), 0),
    "timeout": ("sk", frozenset({"--signal", "--kill-after"}), 1),
    "nice": ("n", frozenset({"--adjustment"}), 0),
    "ionice": ("cnpPtu", frozenset({"--class", "--classdata", "--pid", "--pgid", "--type", "--uid"}), 0),
    "xargs": (
        "adEILnPs",
        frozenset({"--arg-file", "--delimiter", "--max-lines", "--max-args", "--max-procs", "--max-chars"}),
        0,
    ),
    "exec": ("a", frozenset(), 0),
    "setsid": ("", frozenset(), 0),
    "stdbuf": ("ioe", frozenset({"--input", "--output", "--error"}), 0),
    "caffeinate": ("tw", frozenset(), 0),
}


@dataclass
class _Call:
    """One invocation: its unquoted words, the heredoc and here-string bodies fed to it, and whether a pipe feeds it."""

    words: list[str] = field(default_factory=list)
    docs: list[str] = field(default_factory=list)
    piped: bool = False


def _skip_quoted(text: str, pos: int) -> int:
    """The index past the double quote that opens at `pos` (`$(...)` inside it is skipped whole)."""
    i = pos + 1
    while i < len(text):
        if text[i] == "\\":
            i += 2
        elif text.startswith("$(", i):
            i = _close(text, i + 1) + 1
        elif text[i] == '"':
            return i + 1
        else:
            i += 1
    return len(text)


def _close(text: str, start: int) -> int:
    """The index of the `)` matching the `(` at `start`; the text's length when it never closes."""
    depth, i = 0, start
    while i < len(text):
        char = text[i]
        if char == "\\":
            i += 2
            continue
        if char == "'":
            close = text.find("'", i + 1)
            i = len(text) if close < 0 else close + 1
            continue
        if char == '"':
            i = _skip_quoted(text, i)
            continue
        depth += char == "("
        depth -= char == ")"
        if depth == 0:
            return i
        i += 1
    return len(text)


# JUSTIFICATION: a one-shot scanner; `scan` is its whole interface and the rest is its cursor
class _Scanner:  # pylint: disable=too-few-public-methods,too-many-instance-attributes
    """Walks the text once, quote by quote, and cuts it into invocations plus the scripts inside substitutions."""

    def __init__(self, text: str) -> None:
        self.text = text
        self.pos = 0
        self.calls = [_Call()]
        self.subs: list[str] = []  # the text of every `$(...)` and backtick substitution
        self.word: list[str] | None = None  # None: between words
        self.doc_strip: bool | None = None  # set right after `<<`: the next word is the delimiter
        self.herestring = False  # set right after `<<<`: the next word is a script
        self.pending: list[tuple[_Call, str, bool]] = []

    def scan(self) -> tuple[list[_Call], list[str]]:
        """Every invocation in the text, and the text of every substitution in it."""
        handlers = {
            "'": self._single, '"': self._double, "\\": self._escape, "\n": self._newline, " ": self._blank,
            "\t": self._blank, ";": self._cut, "(": self._paren, ")": self._cut, "|": self._pipe, "&": self._ampersand,
            "<": self._angle, "#": self._hash, "$": self._dollar, "`": self._backtick,
        }  # fmt: skip
        while self.pos < len(self.text):
            handlers.get(self.text[self.pos], self._plain)()
        self._end_word()
        return self.calls, self.subs

    def _plain(self) -> None:
        self._add(self.text[self.pos])
        self.pos += 1

    def _blank(self) -> None:
        self._end_word()
        self.pos += 1

    def _pipe(self) -> None:
        if self.text.startswith("||", self.pos):
            self._cut(2)
            return
        self._cut(2 if self.text.startswith("|&", self.pos) else 1)
        self.calls[-1].piped = True

    def _paren(self) -> None:
        # `((1<<2))` is arithmetic, not two subshells and a heredoc; a `;`, `&` or `|` inside means nested subshells.
        if self.word is None and not self.calls[-1].words and self.text.startswith("((", self.pos):
            end = _close(self.text, self.pos)
            if (
                end < len(self.text)
                and self.text[end - 1] == ")"
                and not re.search(r"[;&|]", self.text[self.pos : end])
            ):
                self.pos = end + 1
                return
        self._cut()

    def _angle(self) -> None:
        if self.text.startswith("<<<", self.pos):
            self._end_word()
            self.pos += 3
            self.herestring = True
        elif self.text.startswith("<<", self.pos):
            self._heredoc_mark()
        else:
            self._plain()

    def _hash(self) -> None:
        if self.word is None:
            self._comment()
        else:
            self._plain()

    def _dollar(self) -> None:
        if self.text.startswith("$((", self.pos):  # arithmetic: its text is a value, and `<<` in it is a shift
            end = min(_close(self.text, self.pos + 1) + 1, len(self.text))
            self._add(self.text[self.pos : end])
            self.pos = end
        elif self.text.startswith("$(", self.pos):
            self._substitute(_close(self.text, self.pos + 1), self.pos + 2)
        else:
            self._plain()

    def _substitute(self, end: int, inner_start: int) -> None:
        self.subs.append(self.text[inner_start:end])
        self._add("")
        self.pos = end + 1

    def _backtick(self) -> None:
        i = self.pos + 1
        while i < len(self.text) and self.text[i] != "`":
            i += 2 if self.text[i] == "\\" else 1
        end = min(i, len(self.text))
        self.subs.append(self.text[self.pos + 1 : end].replace("\\`", "`"))
        self._add("")
        self.pos = end + 1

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
        elif self.herestring:
            self.calls[-1].docs.append(word)
            self.herestring = False
        else:
            self.calls[-1].words.append(word)

    def _cut(self, width: int = 1) -> None:
        self._end_word()
        self.calls.append(_Call())
        self.pos += width

    def _ampersand(self) -> None:
        # `2>&1`, `>&2` and `&>file` are redirections: part of the word, not a command separator.
        prev = self.text[self.pos - 1] if self.pos else ""
        if (prev != "" and prev in "<>") or self.text.startswith("&>", self.pos):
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
            elif self.text.startswith("$((", self.pos):
                self._dollar()
                continue
            elif self.text.startswith("$(", self.pos):
                self._substitute(_close(self.text, self.pos + 1), self.pos + 2)
                continue
            elif self.text[self.pos] == "`":
                self._backtick()
                continue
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


def _skip_options(words: list[str], i: int, short_value: str, long_value: frozenset[str]) -> int:
    """The index past the leading flags at `words[i:]`, counting the value of each flag that takes one."""
    while i < len(words) and words[i].startswith("-") and words[i] != "-":
        arg, i = words[i], i + 1
        if arg == "--":
            break
        if arg.startswith("--"):
            i += 1 if "=" not in arg and arg in long_value else 0
            continue
        for pos, char in enumerate(arg[1:], 1):  # a cluster such as `-Eu bot`: the value follows its last flag
            if char in short_value:
                i += 1 if pos == len(arg) - 1 else 0
                break
    return i


def _command(words: list[str]) -> list[str]:
    """The invocation's real command and arguments, past keywords and wrappers."""
    i = 0
    while i < len(words):
        name = _base(words[i])
        if name in _KEYWORDS or _ASSIGN.match(words[i]):
            i += 1
        elif name in _WRAPPERS:
            short_value, long_value, positionals = _WRAPPERS[name]
            i = _skip_options(words, i + 1, short_value, long_value)
            while i < len(words) and _ASSIGN.match(words[i]):
                i += 1
            i += positionals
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


def _positional(args: list[str], start: int) -> int:
    """The index of the first word at or after `start` that is not a flag or a flag's value (`len(args)` if none)."""
    i = start
    while i < len(args) and args[i].startswith("-") and args[i] != "-":
        arg, i = args[i], i + 1
        name, value = _split_flag(arg)
        if name in _GH_GLOBAL_VALUE_FLAGS and not value and i < len(args):
            i += 1
    return i


def _gh_creates_pr(args: list[str]) -> bool:
    """`gh pr create` or its alias `gh pr new`, or a `gh api` POST to pulls, past flags such as `-R o/r`."""
    first = _positional(args, 0)
    group = args[first] if first < len(args) else ""
    if group == "api":
        return _api_creates_pr(args[first + 1 :])
    if group != "pr":
        return False
    sub = _positional(args, first + 1)
    return sub < len(args) and args[sub] in ("create", "new")


def _dash_c(args: list[str]) -> str | None:
    """The script of `bash -c '<script>'`, past `-o name`, `--norc` and combined flags (`-ec`, `-lc`); else None."""
    has_c, i = False, 0
    while i < len(args) and args[i][:1] in ("-", "+") and args[i] not in ("-", "+"):
        arg, i = args[i], i + 1
        if arg == "--":
            break
        if arg.startswith("--"):
            i += 1 if arg in ("--rcfile", "--init-file") else 0
            continue
        for pos, char in enumerate(arg[1:], 1):
            has_c = has_c or (char == "c" and arg[0] == "-")
            if char in "oO":
                i += 1 if pos == len(arg) - 1 else 0
                break
    return args[i] if has_c and i < len(args) else None


def _ssh_script(args: list[str]) -> str | None:
    """The remote command of `ssh [options] host command...`, None when there is none."""
    host = _skip_options(args, 0, _SSH_VALUE_SHORT, frozenset())
    return " ".join(args[host + 1 :]) if host + 1 < len(args) else None


def _fed(calls: list[_Call], idx: int) -> list[str]:
    """Scripts that reach the shell at `calls[idx]` on stdin: its own heredocs and here-strings, and the pipeline's."""
    scripts = list(calls[idx].docs)
    j = idx
    while j > 0 and calls[j].piped:
        j -= 1
        scripts += calls[j].docs
        argv = _command(calls[j].words)
        if argv and _base(argv[0]) in ("echo", "printf"):
            scripts.append(" ".join(arg for arg in argv[1:] if not arg.startswith("-")))
    return scripts


def _call_creates_pr(calls: list[_Call], idx: int, depth: int) -> bool:
    argv = _command(calls[idx].words)
    if not argv:
        return False
    name, args = _base(argv[0]), argv[1:]
    if name == "gh":
        return _gh_creates_pr(args)
    if name == "eval":
        return _creates_pr(" ".join(args), depth + 1)
    scripts: list[str] = []
    if name in _SHELLS:
        script = _dash_c(args)
        scripts = [script] if script is not None else _fed(calls, idx)
    elif name == "ssh":  # the remote command, and a heredoc that feeds the remote shell
        script = _ssh_script(args)
        scripts = [*calls[idx].docs, *([script] if script is not None else [])]
    return any(_creates_pr(script, depth + 1) for script in scripts)


def _creates_pr(text: str, depth: int) -> bool:
    if depth > MAX_DEPTH:
        return False
    calls, subs = _Scanner(text).scan()
    if any(_creates_pr(sub, depth + 1) for sub in subs):
        return True
    return any(_call_creates_pr(calls, idx, depth) for idx in range(len(calls)))


def makes_pr(command: str) -> bool:
    """True when a Bash command creates a pull request: `gh pr create` or a `gh api` POST to .../pulls."""
    return _creates_pr(command, 0)


def mentions_pr_create(command: str) -> bool:
    """True when the raw command has `gh` and `pr create` (or `pr new`) as words: a PR the tokenizer may have missed."""
    return bool(_GH_WORD.search(command) and _PR_CREATE_WORDS.search(command))
