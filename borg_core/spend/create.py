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
# Words that hand command position to the next word: `exec bash`, `env A=1 sh`, `if bash`, `time bash`, `! bash`.
_PREFIXES = frozenset(
    {
        "exec",
        "command",
        "env",
        "{",
        "if",
        "then",
        "elif",
        "else",
        "do",
        "while",
        "until",
        "!",
        "time",
        "sudo",
        "timeout",
    }
)
# A `#` right after one of these (or at the start of the text) begins a bash comment; `fix#563` does not.
_WORD_START = frozenset(" \t\r\n;&|()<>")
# A create that may run more than once: a loop (`for`/`while`/`until`/`select` ... `do`), a function, `xargs`,
# `parallel`, `find -exec`. Read from the command words of the parsed call, never from prose.
_LOOP_HEADS = frozenset({"for", "while", "until", "select"})
_FAN_OUT = frozenset({"xargs", "parallel"})
_FIND_RUNS = frozenset({"-exec", "-execdir", "-ok", "-okdir"})
_ASSIGNMENT = re.compile(r"\w+=")
_DELIMITER = re.compile(r"[A-Za-z_]\w*")
# What `pr_count` returns for a create that may repeat: every PR URL its output holds counts.
UNBOUNDED = 1 << 20


@dataclass(frozen=True)
class _Seen:
    """What a scan found: creates, other URL printers, and whether a create may run more than once."""

    creates: int = 0
    prints: int = 0
    repeats: bool = False


def _merge(*scans: _Seen) -> _Seen:
    """The scans together: counts added, repeats any-of."""
    return _Seen(sum(s.creates for s in scans), sum(s.prints for s in scans), any(s.repeats for s in scans))


def _words(command: str) -> list[str]:
    lex = shlex.shlex(command, posix=True, punctuation_chars=_PUNCTUATION)
    lex.whitespace_split = True
    lex.commenters = ""
    return list(lex)


def _uncomment(text: str, quote: str = "") -> tuple[str, str]:
    """`text` without its bash comments, and the quote still open at its end ("" if none); one pass, quotes as shlex.

    `quote` is the quote already open where `text` starts. A `#` begins a comment at the start of a word outside quotes
    and runs to the end of its line. A quote that opens inside a comment never opens.
    """
    kept: list[str] = []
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
    return "".join(kept), quote


def _punctuation(word: str) -> bool:
    """Whether a shlex token is separators or redirections only."""
    return bool(word) and all(char in _PUNCTUATION for char in word)


def _leads_shell(run: list[str]) -> bool:
    """Whether a command runs a shell: its first word, past assignments, `_PREFIXES`, dash flags (and `-u NAME`, only
    after `env` or `sudo`) and the duration after `timeout`. The wrapper set is frozen (docs/agents/commands.md)."""
    duration, skip, wrapper = False, False, ""
    for word in run:
        if skip:
            skip = False
        elif _ASSIGNMENT.match(word) or word in _PREFIXES:
            duration = duration or word == "timeout"
            wrapper = word if word in _PREFIXES else wrapper
        elif word.startswith("-") and len(word) > 1:
            skip = word == "-u" and wrapper in ("env", "sudo")
        elif duration:
            duration = False
        else:
            return _base(word) in _SHELLS
    return False


def _redirects_in(word: str, pos: int) -> bool:
    """Whether `word` has a `<<` at `pos` that is not part of a `<<<` here-string."""
    return word.startswith("<<", pos) and word[pos - 1 : pos] != "<" and not word.startswith("<<<", pos)


def _terminator(after: list[str]) -> tuple[str, bool]:
    """The terminator word after a `<<` and whether it is `<<-`: `-WORD` or `-` then WORD; "" when there is none."""
    dash = bool(after) and after[0].startswith("-")
    name = (after[0][1:] or "".join(after[1:2])) if dash else "".join(after[:1])
    return name, dash


def _opened(after: list[str]) -> list[tuple[str, bool]]:
    """The one heredoc a `<<` opens, as a (terminator, `<<-`) pair; none when the terminator is not a plain name."""
    name, dash = _terminator(after)
    return [(name, dash)] if _DELIMITER.fullmatch(name) else []


def _openers(words: list[str], nested: bool = False) -> tuple[list[tuple[str, bool]], bool]:
    """The heredocs these shlex tokens open as (terminator, `<<-`) pairs, and whether a shell command reads them.

    shlex hands `<<` back only outside quotes, so quoted text never opens one; it may come glued to other punctuation
    (`)<<`, `;<<`), and `<<-` comes as `<<` then `-` and a word, or `<<` then `-WORD`. The terminator is the next word
    that is not `-`. The paren characters are counted one by one, so `$((1+2))` and `)))` balance: a `<<` inside
    `((...))` is arithmetic. `nested` stops at the `)` that closes the `$(` the tokens started in. A shell is a command
    word only in command position, never an argument.
    """
    found: list[tuple[str, bool]] = []
    parens, end = 0, len(words)
    arith: list[int] = []
    for idx, word in enumerate(words):
        if not _punctuation(word):
            continue
        if word.startswith("(("):
            arith.append(parens)
        for pos, char in enumerate(word):
            if char == "(":
                parens += 1
            elif char == ")":
                parens -= 1
                arith[:] = [level for level in arith if level < parens]
            elif not arith and _redirects_in(word, pos):
                found.extend(_opened(words[idx + 1 :]))
            if nested and parens < 0:
                end = idx + 1
                break
        else:
            continue
        break
    return found, any(_leads_shell(run) for _, run in _commands(words[:end]))


def _heredocs(text: str, nested: bool = False) -> list[tuple[str, bool]]:
    """What `_openers` finds in `text`; none when shlex cannot read it. A shell-read heredoc is commands: none."""
    try:
        found, shell = _openers(_words(_backticks(text)), nested)
    except ValueError:
        return []
    return [] if shell else found


def _substitution_tail(kept: str) -> str | None:
    """The text after the last `$(` of a double-quoted line, None when it has none; `\\$(` is literal, not a `$(`."""
    found = list(re.finditer(r"(?<!\\)(?:\\\\)*\$\(", kept))
    return kept[found[-1].end() :] if found else None


def _logical_lines(text: str) -> list[str]:
    """The lines of `text` without their comments; a line that opens a quote is joined with the lines up to its close.

    A multi-line `-m "..."` or `--body "..."` is one command line, not several, whatever the command. The quote state
    is carried from one line to the next, so the text is read once. A quote that never closes (a truncated command)
    leaves its lines apart, so one stray quote cannot swallow the commands after it. The lines of a heredoc body, up
    to its terminator, are data: they are neither joined nor read as commands, and a quote in them changes nothing.
    A heredoc is found in the shlex tokens of the whole joined line, never in quoted text, or in the tail after the
    last `$(` of a line that ends inside double quotes (`"$(cat <<'EOF'`). Its terminator is the exact word, or for
    `<<-` the word after leading tabs. A heredoc a shell reads (`bash <<EOF`, `... | bash`) is commands, so its lines
    stay lines.
    """
    out: list[str] = []
    pending: list[str] = []
    kept_lines: list[str] = []
    quote = ""
    ends: list[tuple[str, bool]] = []
    for line in text.splitlines():
        if ends:
            word, dash = ends[0]
            ends = ends[1:] if (line.lstrip("\t") if dash else line.rstrip("\r")) == word else ends
            continue
        pending.append(line)
        kept, quote = _uncomment(line, quote)
        kept_lines.append(kept)
        if quote:
            tail = _substitution_tail(kept) if quote == '"' else None
            if tail is not None:
                ends = _heredocs(tail, nested=True)
            continue
        joined = "\n".join(kept_lines)
        out.append(joined)
        pending, kept_lines = [], []
        ends = _heredocs(joined)
    return out + [_uncomment(line)[0] for line in pending]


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


def _commands(words: list[str]) -> list[tuple[str, list[str]]]:
    """The words split at the separators shlex returns as tokens (`;`, `&&`, `||`, `|`, `&`, `(`, `)`).

    Each command comes with the separator before it ("" for the first).
    """
    runs: list[tuple[str, list[str]]] = [("", [])]
    for word in words:
        if _punctuation(word):
            runs.append((word, []))
        else:
            runs[-1][1].append(word)
    return runs


def _shell_flag(word: str) -> bool:
    """`-c`, also `-ec` and `-lc`: a short-flag group ending in `c`."""
    return word.startswith("-") and not word.startswith("--") and word.endswith("c")


def _bodies(first: str, run: list[str], defines: bool, bodies: list[bool]) -> list[bool]:
    """The open `do ... done` and `{ ... }` bodies after this command, True for a loop's or a function's.

    A `{` is a function's body after `name()` or `name ()` (`defines`) or `function name`; any other `{` (a bare group,
    a case arm's `a) {`) is a plain group. A `{` on the line after `name()` is not seen: that undercounts.
    """
    if first in ("done", "}"):
        return bodies[:-1]
    if first == "{":
        return [*bodies, defines]
    return [*bodies, True] if first == "do" or (first == "function" and "{" in run) else bodies


def _repeats(first: str, run: list[str], gh: int | None, bodies: list[bool]) -> bool:
    """Whether this command runs more than once: inside an open loop or function body, in a loop's own command line
    (`while gh pr create; do`), or fanned out (`xargs` or `parallel` before its `gh`, `find -exec`)."""
    lead = run if gh is None else run[:gh]
    return (
        any(bodies)
        or first in _LOOP_HEADS
        or any(_base(word) in _FAN_OUT for word in lead)
        or (_base(first) == "find" and bool(_FIND_RUNS & set(run)))
    )


def _scan_run(defines: bool, run: list[str], bodies: list[bool]) -> _Seen:
    """What one command holds, counting what `-c`, `eval` and `$(...)` strings hold."""
    gh = _gh_index(run)
    first = next((word for word in run if not _ASSIGNMENT.match(word)), "")
    bodies[:] = _bodies(first, run, defines, bodies)
    seen = _Seen()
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
    seen = _merge(seen, *(_scan(text) for text in inner))
    return _Seen(seen.creates, seen.prints, seen.repeats or (seen.creates > 0 and _repeats(first, run, gh, bodies)))


def _scan_line(line: str, bodies: list[bool]) -> _Seen:
    """What one logical line holds; a line shlex cannot read (a quote never closed) holds nothing."""
    try:
        words = _words(_backticks(line))
    except ValueError:
        return _Seen()
    runs = _commands(words)
    seen = _Seen()
    for idx, (sep, run) in enumerate(runs):
        # `name()` or `name ( )`: the `()` token (or `(` then `)`) right after a command with words.
        spaced = sep == ")" and idx >= 2 and runs[idx - 1] == ("(", [])
        defines = (sep.endswith("()") or spaced) and bool(runs[idx - 1 - spaced][1] if idx else False)
        seen = _merge(seen, _scan_run(defines, run, bodies))
    return seen


def _scan(command: str) -> _Seen:
    """What a command holds. A `\\` continuation is joined, and so is a line that opens a quote."""
    text = command.replace("\\\r\n", "").replace("\\\n", "")
    if "gh" not in text:
        return _Seen()
    bodies: list[bool] = []
    seen = _Seen()
    for line in _logical_lines(text):
        seen = _merge(seen, _scan_line(line, bodies))
    return seen


def pr_count(command: str) -> int:
    """How many PR URLs the call's result may count: one per create, any number for a create that may repeat.

    A create is a `gh pr create`, `gh pr new` or `gh api` POST to `.../pulls` that shlex reads as a command. Each line
    is read on its own (a quoted string that spans lines is one line), so a quote a heredoc body leaves open cannot
    swallow the lines after it. A line shlex cannot read (a quote never closed) holds nothing: no create, no printer,
    no loop. That undercounts; `--cross-check` shows the gap. The create repeats only when a loop, function, `xargs`,
    `parallel` or `find -exec` wraps it, not when one merely appears elsewhere in the call.

    0 when no create is found, or when another command in the call prints a PR URL too (`gh pr view`, `gh pr edit`,
    `gh api`): its line cannot be told from the create's, so the call counts nothing. That undercounts; `--cross-check`
    lists the PR.
    """
    seen = _scan(command)
    if seen.prints or not seen.creates:
        return 0
    return UNBOUNDED if seen.repeats else seen.creates
