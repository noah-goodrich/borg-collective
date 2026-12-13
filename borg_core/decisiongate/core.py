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

from borg_core.recon import core as recon_core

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
_INLINE_LABEL = re.compile(r"[.!?]\s+(?P<label>" + _PHRASE + _COUNT + r"\s*(?P<after>:.*))$", re.IGNORECASE)
# "Decide whether to merge #12 or close it." / "You should decide whether ...": the Decisions rule's own example, a
# request with no label and no colon. It opens a line or a sentence; "I decided whether" and "we decide which" do not.
_DECIDE_SENTENCE = re.compile(
    r"(?:" + _MARKUP + r"|[.!?]\s+)(?P<ask>(?:please\s+)?(?:you\s+(?:should|need\s+to|must|have\s+to|can)\s+)?"
    r"decide\s+(?:whether|if|which|what|how|between|on)\b.*)$",
    re.IGNORECASE,
)
# The label a /borg-link page paints its chores under (skills/borg-link/SKILL.md step 2): the label and its own lines
# are exempt from the gate, since a chore ("rotate the demo token (#560)") is never a decision.
_CHORES = re.compile(_MARKUP + r"chores?" + _COUNT + r"\s*:(?P<rest>.*)$", re.IGNORECASE)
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
# What follows a none-word after a `;`, `,` or dash is judged by a narrower cue: a bare ` or ` there is a list ("none,
# all merged or closed"), a `?` or a decision verb is a question ("none; merge now or wait?").
_LATER_CUE = re.compile(
    r"\?(?=[\s)\]}\"'”’*_`]|$)|\b(?:decide|choose|pick|approve|go/no-go|say\s+go|whether|confirm)\b", re.IGNORECASE
)
_CLAUSE_BREAK = re.compile(r"[;,—–]|\s-\s")
_PAST_IRREGULAR = frozenset(
    "chose made went took ran gave found built kept sent wrote did had was were said got left began brought bought "
    "came held lost met paid saw sold told thought won".split()
)
_NOT_PAST = frozenset({"embed", "shred", "hundred", "sacred", "naked", "wicked", "kindred"})
# -ed words that ask rather than report: "Recommended option is to merge #12" is a request, not a past-tense report.
_REQUEST_WORDS = frozenset(
    {"recommended", "proposed", "suggested", "needed", "required", "requested", "desired", "preferred", "expected"}
)
# Content that says the matter is closed, so a label over it reports and does not ask. Checked only when no choice cue
# is present: "already handled in #12", "all resolved", "zero", "only if CI fails again".
_CLOSED_WORDS = frozenset(
    {
        "already",
        "resolved",
        "settled",
        "answered",
        "handled",
        "done",
        "complete",
        "completed",
        "finished",
        "zero",
        "moot",
    }
)
_CLOSED_OPEN = re.compile(r"^[\s*_`\"'(]*(?:only\s+if|if|unless|once|when|no)\b", re.IGNORECASE)
_HEADING = re.compile(r"^\s*#{1,6}\s")
_MARKER_PREFIX = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+")
_QUESTION_ITEM = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+.*\?(?=[\s)\]}\"'”’*_`]|$)")
_WORD = re.compile(r"[A-Za-z][A-Za-z'-]*")
# Words a decision line shares with every other, so they say nothing about which decision it is.
_STOP = frozenset(
    "needs need noah you your yours waits waiting wait blocked awaiting decide decision decisions needed required call "
    "open question questions whether which should would could with this that have then than them what when where "
    "from into about also just only still will been being were does done some more most much many such".split()
)
# A decision line that points back at the ask ("the question above, pending") covers nothing new.
_POINTER = re.compile(r"\b(?:above|below|pending|asked|the\s+(?:question|card|prompt|ask)s?)\b", re.IGNORECASE)
# A list of questions the person asked ("What you asked:", "Your questions:") is a recap, not a request.
_RECAP_HEAD = re.compile(
    r"\b(?:you\s+(?:asked|raised|wondered)|your\s+questions?|asked\s+by\s+you|questions?\s+(?:from|by)\s+you)\b",
    re.IGNORECASE,
)
# A message names a ref only as `#98`, `owner/repo#98` or a GitHub URL: "pull 5 more rows" and "retry the issue 3
# times" are prose. The word forms (`PR 98`, `PR #98`, `pull 98`, `issue 98`) widen what an ask's text covers, and
# cover a final-message decision line whose only refs are word forms when every number was asked (never a gap).
_REF = re.compile(r"#(\d+)|github\.com/[\w.-]+/[\w.-]+/(?:issues|pull)/(\d+)", re.IGNORECASE)
_ASK_REF = re.compile(_REF.pattern + r"|\b(?:pr|pull(?:\s+request)?|issue)s?\s*#?(\d+)", re.IGNORECASE)
# What follows the last `?` of a list item when the item is an answered question ("Does CI pass? Yes, all green."), so
# the item reports and does not ask. "Recommended: yes" after the `?` is a request and stays one.
_ANSWER = re.compile(
    r"^[\s*_`\"'(]*(?:yes|yep|yeah|no|nope|ok|okay|pass(?:es|ed|ing)?|fail(?:s|ed|ing)?|done|true|false|correct"
    r"|confirmed)\b",
    re.IGNORECASE,
)
# A paragraph under an Open questions heading that states an unknown and names what settles it is research, not a
# request: "How the cache behaves under load is unknown; the eval will measure it."
_UNKNOWN = re.compile(
    r"\b(?:unknown|unclear|untested|unmeasured|tbd|not\s+(?:yet\s+)?(?:known|measured|tested|determined))\b",
    re.IGNORECASE,
)
_SETTLER = re.compile(
    r"\bwill\s+(?:measure|show|tell|reveal|settle|resolve|answer|determine)\b"
    r"|\b(?:the|an?)\s+(?:eval|experiment|benchmark|test|measurement|spike|study)\b"
    r"|\bto\s+be\s+(?:measured|determined)\b|\b(?:measured|settled|resolved|answered)\s+by\b",
    re.IGNORECASE,
)
# The head of a list of the model's own steps, and the verbs such a step opens with: "Decide whether the fix belongs in
# core or hook" among them is a step the model takes, not a request.
_PLAN_HEAD = re.compile(r"^\W*(?:the\s+)?(?:plan|steps?|next(?:\s+steps?)?|to-?do|approach)\b", re.IGNORECASE)
_BARE_DECIDE = re.compile(r"decide\b", re.IGNORECASE)
_STEP_VERBS = frozenset(
    "read run write add fix update check test ship review open commit push build grep search look inspect verify "
    "create edit remove refactor implement deploy release investigate find list collect draft".split()
)


def _is_research(text: str) -> bool:
    """True when `text` states an unknown and names what settles it, with no choice cue."""
    return not _CUE.search(text) and bool(_UNKNOWN.search(text) and _SETTLER.search(text))


def _prose_lines(text: str) -> list[str]:
    """The lines of `text` outside fenced code, indented code and block quotes, so a painted page (one fenced block,
    its own Waits on you block with it) is never judged and the prose around it is.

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


def _says_none(content: str) -> bool:
    """True when `content` opens with a none-word and does not go on to a request.

    "none yet", "nothing right now" and "none, all merged or closed" mean none. "None of these block it, but pick A or
    B" does not: `none of` is not a none-word, and a `but`/`except`/`however` clause with a choice cue is a request.
    Neither is "Nothing else blocks #12; merge now or wait for review?": a clause after a `;`, `,` or dash that asks
    (a `?` or a decision verb) is a request."""
    found = _NONE.match(_MARKER_PREFIX.sub("", content.strip()))
    if not found:
        return False
    contrast = _CONTRAST.search(found["rest"])
    if contrast and _CUE.search(contrast["carries"]):
        return False
    later = _CLAUSE_BREAK.split(found["rest"], maxsplit=1)
    return not (len(later) > 1 and _LATER_CUE.search(later[1]))


def _is_past_word(word: str) -> bool:
    """True for a past-tense verb: an -ed word (not -eed, not a few nouns and adjectives, not a request word such as
    "Recommended") or a common irregular verb."""
    word = word.lower()
    if word in _PAST_IRREGULAR:
        return True
    return (
        len(word) > 4
        and word.endswith("ed")
        and not word.endswith("eed")
        and word not in _NOT_PAST
        and word not in _REQUEST_WORDS
    )


def _is_closed(content: str) -> bool:
    """True when `content` reports a closed matter, so a label over it is no request: a none-word ("none yet"), or
    content with no choice cue that opens with a condition ("only if CI fails again") or names something done: a
    past-tense verb anywhere ("the team picked option A in #12 last week") or a closed word ("all resolved", "already
    handled in #12", "zero"). A `?`, ` or ` or decision verb always makes it a request ("Shipped A, roll back or
    keep?")."""
    if _says_none(content):
        return True
    if _CUE.search(content):
        return False
    text = _MARKER_PREFIX.sub("", content.strip())
    if _is_research(text) or _CLOSED_OPEN.match(text):
        return True
    return any(word.lower() in _CLOSED_WORDS or _is_past_word(word) for word in _WORD.findall(text))


def _plain(line: str) -> str:
    """`line` without markdown emphasis (`**Needs Noah:**`, `__x__`, `*x*`), so a label inside bold or italics reads
    like a bare one. Heading marks and list markers stay: `_MARKUP` skips them."""
    return _EMPHASIS.sub("", line.rstrip())


def _starts_label(line: str) -> bool:
    line = _plain(line)
    return bool(_LABEL.match(line) or _INLINE_LABEL.search(line) or _DECIDE_SENTENCE.search(line))


def _block_span(lines: list[str], index: int) -> list[int]:
    """The indexes of the block under a bare label: its list items, or its paragraph up to a blank line, heading or
    label."""
    span: list[int] = []
    listy = False
    for number in range(index + 1, len(lines)):
        line = lines[number]
        if not line.strip():
            if span and not listy:
                break
            continue
        if _HEADING.match(line) or _starts_label(line):
            break
        item = bool(_MARKER_PREFIX.match(line))
        if not span:
            listy = item
        elif listy and not item and not line[0].isspace():
            break
        span.append(number)
    return span


def _block_after(lines: list[str], index: int) -> list[str]:
    """The block under a bare label (`_block_span`), as lines."""
    return [lines[number] for number in _block_span(lines, index)]


def _without_chores(lines: list[str]) -> list[str]:
    """`lines` with the `Chores:` label and its own chores blanked: a chore is never a decision, so a ref or a cue word
    there blocks nothing. Exempt, and nothing wider:

    - an inline `Chores: ...` line, from the label up to the next decision label on that same line (text after a
      second label is judged);
    - the list items directly under a bare `Chores:` line, up to the first blank line or non-list line. A paragraph
      under a bare label is not exempt.

    A chore that asks (a clause ending in an unanswered `?`) is a decision relabelled: the label becomes `Decide:` and
    the asking text stays, so it is judged. `Chores:` mid-sentence, quoted or fenced exempts nothing."""
    kept = list(lines)
    for index, line in enumerate(lines):
        found = _CHORES.match(_plain(line))
        if not found:
            continue
        rest = found["rest"].strip()
        if rest:
            label = _INLINE_LABEL.search(rest)
            chore = rest[: len(rest) - len(label["label"])] if label else rest
            kept[index] = "Decide: " + rest if _asks(chore) else (label["label"] if label else "")
            continue
        numbers = [index + 1 + step for step, _ in enumerate(_leading_items(lines[index + 1 :]))]
        paragraph = not numbers
        if paragraph:
            numbers = _paragraph_numbers(lines, index)
        asking = [number for number in numbers if _asks(lines[number])]
        kept[index] = "Decide:" if asking else ""
        if not paragraph:
            for number in numbers:
                kept[number] = kept[number] if number in asking else ""
    return kept


def _leading_items(rest: list[str]) -> list[str]:
    """The list items at the top of `rest`, up to the first blank line or line that is not a list item."""
    items: list[str] = []
    for line in rest:
        if not _MARKER_PREFIX.match(line):
            break
        items.append(line)
    return items


def _paragraph_numbers(lines: list[str], index: int) -> list[int]:
    """The indexes of the non-blank lines right under `lines[index]`, up to the first blank line."""
    span: list[int] = []
    for number in range(index + 1, len(lines)):
        if not lines[number].strip():
            break
        span.append(number)
    return span


def _request_text(lines: list[str], index: int) -> str:
    """The request a label at `lines[index]` makes (the label from its phrase on, and the block under a bare label), or
    '' when the line is no request.

    A label phrase must be followed by `:`, a dash, a spaced dash or the end of the line ("call-site" is not a label).
    A bare label (nothing after it) is judged by the block under it, its list items or paragraph: closed lines
    (`_is_closed`) are dropped, and it is a request when a decision label (`Decide`, `Open questions`, ...) has a line
    left, or when a chore label (`Needs you`, `Waits on you`) has a line left that carries a choice cue. A bare label
    over no block at all (`Your call.`) is a request. A label with inline content is a request when it is a decision
    label whose content is not closed ("Decide: shipped A last week." and "Open questions: all resolved." pass, "Your
    call: Shipped A, roll back or keep?" blocks), or, for a chore label, when that content carries a choice cue: a `?`,
    an ` or `, or a decision verb. "Waits on you: rotate the demo token." is a chore, a one-line bullet never asked."""
    line = _plain(lines[index])
    found = _LABEL.match(line)
    head = line
    if not found:
        found = _INLINE_LABEL.search(line)
        head = found["label"] if found else ""
    if not found:
        return ""
    chore = bool(found["chore"])
    after = found["after"] or ""
    if after and not after.strip(":.?-—– "):
        after = ""
    if after:
        content = after.lstrip(":—–- ")
        requested = (not _says_none(content) and bool(_CUE.search(content))) if chore else not _is_closed(content)
        return head if requested else ""
    block = _block_after(lines, index)
    if not block:
        return head
    research = not _MARKER_PREFIX.match(block[0]) and _is_research(" ".join(block))
    kept = [] if research else [item for item in block if not _is_closed(item)]
    if any(_CUE.search(item) for item in kept) or (kept and not chore):
        return "\n".join([head, *kept])
    return ""


def _asks(item: str) -> bool:
    """True when a list item ends a clause with a `?` and does not answer it: nothing after the last `?`, or something
    that is no answer ("Recommended: yes"). "Does CI pass? Yes, all five checks are green." and "Merged #12? Yes" are
    reports: what follows the `?` opens with an answer (`_ANSWER`) or says the matter is closed (`_is_closed`)."""
    ends = [m.end() for m in re.finditer(r"\?(?=[\s)\]}\"'”’*_`]|$)", item)]
    if not ends:
        return False
    tail = _plain(item[ends[-1] :]).strip()
    return not tail or not (_ANSWER.match(tail) or _is_closed(tail))


def _own_step(lines: list[str], index: int) -> bool:
    """True when the list item at `index` is a step in the model's own plan: its list sits under a Plan, Steps or Next
    label, or a sibling item of the same list opens with a work verb ("Read the diff.", "Ship.")."""

    def inside(line: str) -> bool:
        return not line.strip() or bool(_MARKER_PREFIX.match(line)) or line[0].isspace()

    low = high = index
    while low > 0 and inside(lines[low - 1]):
        low -= 1
    while high + 1 < len(lines) and inside(lines[high + 1]):
        high += 1
    if low > 0 and _PLAN_HEAD.match(_plain(lines[low - 1])):
        return True
    for number in range(low, high + 1):
        words = _WORD.findall(_plain(_MARKER_PREFIX.sub("", lines[number], count=1)))
        if number != index and _MARKER_PREFIX.match(lines[number]) and words and words[0].lower() in _STEP_VERBS:
            return True
    return False


def _question_items(lines: list[str]) -> list[str]:
    """The list items that ask (`_asks`), not counting a list under a recap head ("What you asked:", "Your
    questions:"): the head is the last line before the list that is not a list item."""
    head = ""
    items: list[str] = []
    for line in lines:
        if not line.strip():
            continue
        if _MARKER_PREFIX.match(line) or line[0].isspace():
            if _QUESTION_ITEM.match(line) and _asks(line) and not _RECAP_HEAD.search(head):
                items.append(line)
        else:
            head = line
    return items


def decision_texts(text: str) -> list[str]:
    """The decision requests in `text`, one string each: a label line (with the block under a bare label), a "decide
    whether ..." sentence, and each item of a list of two or more questions."""
    lines = _without_chores(_prose_lines(text))
    texts: list[str] = []
    for index, line in enumerate(lines):
        request = _request_text(lines, index)
        if not request and not (_LABEL.match(_plain(line)) or _INLINE_LABEL.search(_plain(line))):
            sentence = _DECIDE_SENTENCE.search(_plain(line))
            request = sentence["ask"] if sentence else ""
            if request and _MARKER_PREFIX.match(line) and _BARE_DECIDE.match(request) and _own_step(lines, index):
                request = ""
        if request:
            texts.append(request)
    items = _question_items(lines)
    return texts + items if len(items) >= 2 else texts


def asks_for_decision(text: str) -> bool:
    """True when `text` holds a decision request addressed to the person (a label line, a "decide whether" sentence,
    or a question list)."""
    return bool(decision_texts(text))


def ask_text(questions: list[Any]) -> str:
    """Everything an AskUserQuestion call put to the person, joined: each question, its header, and each option's label
    and description, so a ref that sits in a header or an option still counts as asked. Not-dict entries are skipped."""
    parts: list[str] = []
    for question in questions:
        if not isinstance(question, dict):
            continue
        parts += [str(question.get("question", "")), str(question.get("header", ""))]
        for option in question.get("options") or []:
            if isinstance(option, dict):
                parts += [str(option.get("label", "")), str(option.get("description", ""))]
    return " ".join(part for part in parts if part)


def _refs(text: str, pattern: re.Pattern[str] = _REF) -> set[str]:
    return {"#" + next(n for n in found if n) for found in pattern.findall(text)}


def _stems(text: str) -> set[str]:
    """The content words of `text` as lowercase 5-letter stems ("merge", "merging" -> "merge"): 4 letters or more, and
    not a word every decision line shares (`_STOP`)."""
    return {w[:5] for w in map(str.lower, _WORD.findall(text)) if len(w) >= 4 and w not in _STOP}


def _echoes_ask(text: str, asked: str) -> bool:
    """True when a decision line that names no issue or PR adds nothing to the ask: it points back at it ("the question
    above, pending"), has no content word, or shares at least half its content words with the ask's text."""
    words = _stems(text)
    return not words or bool(_POINTER.search(text)) or 2 * len(words & _stems(asked)) >= len(words)


def uncovered(final: str, asked: str) -> list[str]:
    """What the decision lines of `final` ask that `asked` (everything the turn's AskUserQuestion calls put, see
    `ask_text`) does not cover, sorted: each `#N` (whether written `#N`, `owner/repo#N` or by GitHub URL) a decision
    line names that no ask did, and each decision line that names no ref and says nothing the ask did not ("an unasked
    decision: ..."). A line whose only refs are word forms (`PR 98`, `pull 98`, `issue 98`) is covered when every one
    was asked; the word forms never gap. Refs outside decision lines are a report ("Merged #10 earlier") and count for
    nothing. The hook and the eval grader both use this; `[]` means every decision was asked."""
    asked_refs = _refs(asked, _ASK_REF)
    gaps: set[str] = set()
    for text in decision_texts(final):
        refs = _refs(text)
        if refs:
            gaps |= refs - asked_refs
        elif (words := _refs(text, _ASK_REF)) and words <= asked_refs:
            continue
        elif not _echoes_ask(text, asked):
            gaps.add("an unasked decision: " + " ".join(text.split())[:60])
    return sorted(gaps)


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


AUTO_CHECKPOINT = "<!-- borg:auto-checkpoint"
CARD_LEAD = "Your checkpoint puts a decision to Noah as a one-line Waits on you item, not a decision card: "


def card_gaps(checkpoint: str) -> list[str]:
    """The titles of the `Waits on you` items of `checkpoint` that are decisions written as one-liners: no
    `decision_card`, and `asks_for_decision` judges `Waits on you: <title>` a decision. An automatic checkpoint (it
    carries the previous one forward verbatim) has none. Pure: text in, titles out."""
    if AUTO_CHECKPOINT in checkpoint:
        return []
    return [
        item["text"]
        for item in recon_core.checkpoint_owned_items(checkpoint)
        if item.get("owner") == "YOU"
        and not item.get("decision_card")
        and asks_for_decision("Waits on you: " + item["text"])
    ]


def card_reason(titles: list[str]) -> str:
    """The block reason of the card check: each flagged title, and where the card format lives."""
    listed = "; ".join(f"{title!r}" for title in titles)
    return (
        f"{CARD_LEAD}{listed}. "
        "Rewrite the checkpoint you just wrote so each of these is a decision card: the title as the item, then "
        "indented sub-bullets with Context, Why open, Options (each with its pros, cons and what choosing it runs) "
        "and Recommend. The format is in references/decision-card.md of the borg-link-up skill. "
        "If an item is a chore or already settled, say so in the checkpoint instead of leaving it under Waits on you."
    )
