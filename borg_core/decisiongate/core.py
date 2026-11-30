"""Pure logic of the decision gate: does a final assistant message ask Noah to decide, and what to tell the model.

WHY THIS EXISTS. On 2026-10-04, 2026-10-15 and 2026-11-25 a session that needed decisions from Noah wrote terse lists
("Needs Noah: #97, close or restate scope") instead of asking through AskUserQuestion with real context. Memory rules
failed twice, so the Stop hook (`hooks/borg-decision-gate.sh`) enforces it: it blocks a turn whose final message holds a
decision request while the turn made no AskUserQuestion call.

PRECISION OVER RECALL. A false positive blocks an innocent report and costs a turn, so only two shapes count, and both
are structural, never a keyword anywhere in prose:

1. a LABEL line: a line that begins with a request phrase (`Needs Noah`, `Needs you`, `Waits on you`, `Decision
   needed`, `Decide`, `Your call`, `Open questions`, ...) and then ends, or continues after a `:` or dash. "Decided:",
   "Decision: shipped" and "I decided" are not labels. A label may also open a sentence after a full stop
   ("Done. Waits on you: #97"). A label whose content opens with `none` (or `nothing`, `n/a`) is not a request, unless
   a `but`/`except`/`however` clause carries a choice. An inline `Needs you` / `Waits on you` chore ("Waits on you:
   rotate the demo token.") is a one-line bullet, not a decision: it counts only with a choice cue (a `?` that ends
   the line or a clause, so not one inside a URL query, ` or `, or the whole word decide, choose, pick, approve,
   go/no-go, say go, whether, confirm: "approved" and "decided" are not cues);
2. a QUESTION LIST: two or more list items that each end in `?`, outside code fences. One closing "Want me to proceed?"
   is conversation, not a decision list.

Fenced code and block quotes are blanked before either test, so a quoted old report or a pasted transcript passes.
No clock, no filesystem, no environment.
"""

from __future__ import annotations

import re
from typing import Any

ASK_TOOL_NAMES = frozenset({"AskUserQuestion", "ask_user_question"})

_FENCE = re.compile(r"^\s*(`{3,}|~{3,})(.*)$")
_QUOTE = re.compile(r"^\s*>")
_MARKUP = r"^\s*(?:#{1,6}\s+|[-*+]\s+|\d+[.)]\s+)?\s*"
_EMPHASIS = re.compile(r"\*\*|__|(?<!\w)[*_]+|[*_]+(?!\w)")
_COUNT = r"(?:\s*\(\d+\))?"
_PHRASE = (
    r"(?:(?P<chore>needs?\s+(?:noah|you|your\s+(?:input|answer|review|sign-?off))"
    r"|waits?\s+on\s+(?:you|noah)|waiting\s+on\s+(?:you|noah)|blocked\s+on\s+(?:you|noah)"
    r"|awaiting\s+(?:your|noah(?:'s)?)\s+(?!(?:decision|call|approval)\b)\w+)"
    r"|(?:needs?\s+your|awaiting\s+(?:your|noah(?:'s)?))\s+(?:decision|call|approval)"
    r"|decisions?\s+(?:needed|required|for\s+(?:you|noah)|waiting)"
    r"|decide|your\s+call|you\s+decide|for\s+you\s+to\s+decide|to\s+decide"
    r"|(?:open\s+)?questions?\s+(?:for|to)\s+(?:you|noah)|open\s+questions?"
    r"|questions?\s+for\s+you)"
)
_AFTER = r"(?P<after>[:—–].*|\s[-—–]\s.*|\.|\?)?"
_LABEL = re.compile(_MARKUP + _PHRASE + _COUNT + r"\s*" + _AFTER + r"\s*$", re.IGNORECASE)
_INLINE_LABEL = re.compile(r"[.!?]\s+" + _PHRASE + _COUNT + r"\s*(?P<after>:.*)$", re.IGNORECASE)
_NOTHING = (
    r"(?:none|nothing|n/?a|nil|no\s+one|no\s+(?:decisions?|questions?|items?|blockers?|asks?|input)"
    r"|no(?=[\s.!]*$)|not\s+(?:needed|required))"
)
_NONE = re.compile(r"^(?:\*\*|__)?\s*" + _NOTHING + r"\b(?!\s+of\b)(?P<rest>.*)$", re.IGNORECASE)
_CONTRAST = re.compile(r"\b(?:but|except|however)\b(?P<carries>.*)$", re.IGNORECASE)
_CUE = re.compile(
    r"\?(?=[\s)\]}\"'”’*_`]|$)|\bor\b|\b(?:decide|choose|pick|approve|go/no-go|say\s+go|whether|confirm)\b",
    re.IGNORECASE,
)
_FIRST_WORD = re.compile(r"^[\s*_`>\"'(\[-]*(?P<word>[A-Za-z]+)")
_PAST_IRREGULAR = frozenset(
    "chose made went took ran gave found built kept sent wrote did had was were said got left began brought bought "
    "came held lost met paid saw sold told thought won".split()
)
_NOT_PAST = frozenset({"embed", "shred", "hundred", "sacred", "naked", "wicked", "kindred"})
_HEADING = re.compile(r"^\s*#{1,6}\s")
_MARKER_PREFIX = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+")
_QUESTION_ITEM = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+.*\?\s*(?:\*\*|__)?\s*$")
# A list of questions the person asked ("What you asked:", "Your questions:") is a recap, not a request.
_RECAP_HEAD = re.compile(
    r"\b(?:you\s+(?:asked|raised|wondered)|your\s+questions?|asked\s+by\s+you|questions?\s+(?:from|by)\s+you)\b",
    re.IGNORECASE,
)
_REF = re.compile(r"#(\d+)|github\.com/[\w.-]+/[\w.-]+/(?:issues|pull)/(\d+)")


def _prose_lines(text: str) -> list[str]:
    """The lines of `text` outside fenced code, indented code and block quotes.

    An indented code block (CommonMark) starts after a blank line, or at the start of the text, with a line indented 4+
    columns, and runs while lines stay indented. It cannot interrupt a paragraph, and inside a list item the 4 columns
    count from the item's content, so a nested list item or a continuation paragraph is prose."""
    kept: list[str] = []
    opener = ""
    state = {"blank": True, "code": False, "column": 0}
    for line in text.splitlines():
        found = _FENCE.findall(line)
        if found and not opener:
            run, rest = found[0]
            if run[0] == "`" and "`" in rest:
                kept.append(line)
                state["blank"] = False
                continue
            opener = run
            state["code"] = False
            continue
        if found:
            run, rest = found[0]
            if run[0] == opener[0] and len(run) >= len(opener) and not rest.strip():
                opener = ""
                state["blank"] = True
            continue
        if opener or _in_indented_code(state, line):
            continue
        if not _QUOTE.match(line):
            kept.append(line)
    return kept


def _in_indented_code(state: dict[str, Any], line: str) -> bool:
    """True when `line` belongs to a CommonMark indented code block; updates `state`: whether the last line was blank,
    whether a block is open, and the content column of the list item the text is in (0 outside a list)."""
    if not line.strip():
        state["blank"] = True
        return False
    expanded = line.expandtabs(4)
    indent = len(expanded) - len(expanded.lstrip())
    state["code"] = (state["code"] and indent >= 4) or (state["blank"] and indent >= state["column"] + 4)
    if not state["code"]:
        marker = _MARKER_PREFIX.match(expanded)
        if marker:
            state["column"] = len(marker[0])
        elif state["blank"] and indent < state["column"]:
            state["column"] = 0
    state["blank"] = False
    return bool(state["code"])


def has_fence(text: str) -> bool:
    """True when `text` holds a fenced code block opener on a line of its own."""
    return any(_FENCE.match(line) for line in text.splitlines())


def _says_none(content: str) -> bool:
    """True when `content` opens with a none-word and does not go on to a contrast that carries a request.

    "none yet", "nothing right now" and "none, all merged" mean none. "None of these block it, but pick A or B" does
    not: `none of` is not a none-word, and a `but`/`except`/`however` clause with a choice cue is a request."""
    found = _NONE.match(_MARKER_PREFIX.sub("", content.strip()))
    if not found:
        return False
    contrast = _CONTRAST.search(found["rest"])
    return not (contrast and _CUE.search(contrast["carries"]))


def _opens_past_tense(content: str) -> bool:
    """True when `content` opens with a past-tense verb ("shipped option A last week"): a report, not a request.

    A word ending in -ed (not -eed, not a few nouns and adjectives that end that way) or a common irregular verb."""
    found = _FIRST_WORD.match(content)
    word = found["word"].lower() if found else ""
    if word in _PAST_IRREGULAR:
        return True
    return len(word) > 4 and word.endswith("ed") and not word.endswith("eed") and word not in _NOT_PAST


def _plain(line: str) -> str:
    """`line` without markdown emphasis (`**Needs Noah:**`, `__x__`, `*x*`), so a label inside bold or italics reads
    like a bare one. Heading marks and list markers stay: `_MARKUP` skips them."""
    return _EMPHASIS.sub("", line.rstrip())


def _starts_label(line: str) -> bool:
    line = _plain(line)
    return bool(_LABEL.match(line) or _INLINE_LABEL.search(line))


def _block_after(lines: list[str], index: int) -> list[str]:
    """The block under a bare label: its list items, or its paragraph up to a blank line, heading or label."""
    block: list[str] = []
    listy = False
    for line in lines[index + 1 :]:
        if not line.strip():
            if block and not listy:
                break
            continue
        if _HEADING.match(line) or _starts_label(line):
            break
        item = bool(_MARKER_PREFIX.match(line))
        if not block:
            listy = item
        elif listy and not item and not line[0].isspace():
            break
        block.append(line)
    return block


def _is_label(lines: list[str], index: int) -> bool:
    """True for a request label at `lines[index]`.

    A label phrase must be followed by `:`, a dash, a spaced dash or the end of the line ("call-site" is not a label).
    A bare label (nothing after it) is judged by the block under it, its list items or paragraph: none lines are
    dropped, and it is a request when a remaining line carries a choice cue, or when it is a decision label (not a
    chore label) over list items. A bare label over no block at all (`Your call.`) is a request. A label with inline
    content is a request when it is a decision label (`Decide`, `Open questions`, `Awaiting your decision`, ...) whose
    content is not a past-tense report without a choice cue ("Decide: shipped A last week." passes, "Your call: Shipped
    A, roll back or keep?" blocks), or, for a chore label (`Needs
    you`, `Waits on you`, ...), when that content carries a choice cue: a `?`, an ` or `, or a decision verb. "Waits
    on you: rotate the demo token." is a chore, a one-line bullet that is never asked."""
    line = _plain(lines[index])
    found = _LABEL.match(line) or _INLINE_LABEL.search(line)
    if not found:
        return False
    after = found.group("after") or ""
    if after and not after.strip(":.?-\u2014\u2013 "):
        after = ""
    if after:
        content = after.lstrip(":\u2014\u2013- ")
        if found.group("chore"):
            return not _says_none(content) and bool(_CUE.search(content))
        return not _says_none(content) and (bool(_CUE.search(content)) or not _opens_past_tense(content))
    block = _block_after(lines, index)
    if not block:
        return True
    kept = [line for line in block if not _says_none(line)]
    if any(_CUE.search(line) for line in kept):
        return True
    return bool(kept) and not found.group("chore") and bool(_MARKER_PREFIX.match(block[0]))


def _question_items(lines: list[str]) -> int:
    """How many list items end in `?`, not counting a list under a recap head ("What you asked:", "Your questions:"):
    the head is the last line before the list that is not a list item."""
    head = ""
    count = 0
    for line in lines:
        if not line.strip():
            continue
        if _MARKER_PREFIX.match(line) or line[0].isspace():
            count += bool(_QUESTION_ITEM.match(line)) and not _RECAP_HEAD.search(head)
        else:
            head = line
    return count


def asks_for_decision(text: str) -> bool:
    """True when `text` holds a decision request addressed to the person (a label line, or a question list)."""
    lines = _prose_lines(text)
    for index in range(len(lines)):
        if _is_label(lines, index):
            return True
    return _question_items(lines) >= 2


def unasked_refs(final: str, asked: str) -> list[str]:
    """The issue or PR numbers `final` names that `asked` (the question texts of the turn's AskUserQuestion calls) does
    not, sorted, as `#N` whether written `#N`, `owner/repo#N` or by GitHub URL. A final message that still asks for a
    decision after an ask is covered only when every ref it lists was asked: the hook and the eval grader both use
    this."""

    def refs(text: str) -> set[str]:
        return {"#" + (hash_n or url_n) for hash_n, url_n in _REF.findall(text)}

    return sorted(refs(final) - refs(asked))


def reason() -> str:
    """The block reason: what the model must do instead of leaving the request as text."""
    return (
        "Your final message puts a decision to Noah as plain text that no AskUserQuestion call this turn asked. "
        "Do not leave it as a list. Re-ask EACH open decision through AskUserQuestion (rounds of at most 4), and make "
        "every one stand on its own, written as if Noah has read nothing this session: "
        "(1) what the thing is, in plain words, not a bare PR or issue number; "
        "(2) why it is open and what is blocked on it; "
        "(3) 2 to 4 options, each with its pros, its cons and exactly what choosing it runs; "
        "(4) your recommendation, listed first and marked (Recommended); "
        "(5) a source link (PR, issue, file or commit). "
        "If a decision is already settled or you can make it yourself, drop it from the list instead of asking. "
        "If nothing is left to ask, say so in one line and stop."
    )
