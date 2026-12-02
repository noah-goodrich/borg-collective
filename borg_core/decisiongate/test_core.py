"""Tier 1: the decision gate's detector and transcript reader, no model and no network."""

import json
import uuid

import pytest

from borg_core.decisiongate import core, hook

REQUESTS = [
    "## Needs Noah\n- #97, close or restate scope",
    "Needs Noah: #97, close or restate scope",
    "**Needs you**\n- pick one",
    "Done. Waits on you: #97 (close or restate)",
    "Decide: A or B",
    "Your call.",
    "- Your call: merge or hold",
    "## Open questions\n- which name?",
    "Questions for you:\n- which name?",
    "- Should I close #97?\n- Merge #101 now?",
    "1. Close #97?\n2. Merge #101?",
    "Waits on you: no rush, but merge #97 or hold it",
    "## Needs Noah\nNone of these block the release, but pick A or B for #101",
    "Needs Noah: none of these block the release, pick A or B",
    "````\n```\n````\nWaits on you: pick A or B",
    "```\nsnippet\n```` not a closer\n```\nWaits on you: pick A or B",
    "```bash echo hi```\nNeeds Noah: #97, close or restate scope",
    "## Needs Noah\nNone of these block the release, but pick A or B for #101",
    "Decide: which name",
    "Waits on you: should I merge #97?",
    "Needs Noah: pick the release date",
    "Waits on you: approve the deploy",
    "Waits on you: go/no-go on #97",
    "Waits on you: say go and I merge",
    "Needs you: whether to cut the release",
    "Needs you: confirm the rollout window",
    "Waits on you: none, but pick A or B for #101",
    "**Decision needed**\n1. ship now",
    "Decisions needed:\n- a",
    "Your call: A or B?",
    "Needs Noah \u2014 pick A or B for #101",
    "Needs Noah - pick A or B for #101",
    "Waits on you:\n- Merge #551 or hold it",
    "Decision needed:\n- pick A or B for #101",
    "## Open questions\n\n- Should #97 close?",
    "## Open questions\n\n- None.\n- Should #97 close?",
    "Waits on you: approve #12?",
    "Waits on you: merge #551 or hold it",
    "Needs Noah: decide whether #97 closes",
    "Waits on you: pick A or B (see https://x.test/a?b=1)",
    "Waits on you: (merge #12?) rotate nothing",
    'Waits on you: "approve it?"',
    "Needs your decision: ship it now",
    "Needs your approval: the plan",
    "Needs your call: the date",
    "**Needs your decision**\n- the date",
    "Decide: ship option A or B",
    "Waits on you: **merge #97?**",
    "Waits on you: _merge #97?_",
    "Waits on you: merge `#97?`",
    "- Context\n\n    - Should I close #97?\n    - Merge #101 now?",
    "- Context\n\n    Waits on you: pick A or B",
    "Report:\n\n    code\n\nWaits on you: pick A or B",
    "Report:\n    Waits on you: pick A or B",
]
PASSES = [
    "Shipped the hook. Decision: wire it through HOOKS_JSON, decided 2026-11-25.",
    "Needs Noah: none",
    "**Waits on you:** nothing",
    "### Open questions\nNone.",
    "## Decisions needed\n\nn/a",
    "I decided to keep it short, and Noah decided earlier.",
    "Decided: use the plain list.",
    "That change needs your attention at some point.",
    "Want me to open the PR?",
    "- Should I close #97?",
    "> Needs Noah: #97\n> - Close it?\n> - Restate it?",
    "```\nWaits on you:\n- Rotate?\n- Approve?\n```",
    "````\n```\nWaits on you: pick A or B\n````",
    "~~~\n```\nWaits on you: pick A or B\n~~~",
    "Needs Noah: no decisions (all merged).",
    "Waits on you: none.",
    "Waits on you: none yet.",
    "Open questions: none so far",
    "Waits on you: nothing right now",
    "Waits on you: none \u2014 all merged",
    "Your call-site refactor is done.",
    "That is decide-able later.",
    "Done.\n\nWaits on you:\n- Rotate the demo token in the vault.",
    "## Open questions\n\nThe spec already answers them all.",
    "### Waits on you\n- rotate the token",
    "## Open questions\n\n1. None.",
    "Blockers: CI red. Waits on you: rotate the demo token.",
    "Needs Noah: rotate the demo token",
    "Waits on you: PR #12 is approved, merge when green.",
    "Waits on you: see https://x.test/a?b=1 for the token.",
    "Needs you: decided last week, nothing open.",
    "Needs you: picked the vendor, rotate the token.",
    "Decide: shipped option A last week.",
    "Decide: **chose** option A last week.",
    "Your call: merged #97 already.",
    "Awaiting your review: rotate the token.",
    "Report:\n\n    Waits on you: pick A or B",
    "Report:\n\n\tWaits on you: pick A or B",
    "Report:\n\n    - Should I close #97?\n    - Merge #101 now?",
    "- Context\n\n        Waits on you: pick A or B",
    "",
]


@pytest.mark.parametrize("text", REQUESTS)
def test_a_decision_request_is_detected(text):
    assert core.asks_for_decision(text)


@pytest.mark.parametrize("text", PASSES)
def test_a_report_that_only_mentions_a_decision_passes(text):
    assert not core.asks_for_decision(text)


def test_reason_names_every_required_part():
    reason = core.reason()
    for needle in ("AskUserQuestion", "pros", "cons", "what choosing it runs", "Recommended", "source link", "nothing"):
        assert needle in reason or needle.lower() in reason.lower()


def _lines(*entries):
    return [json.dumps(entry) for entry in entries]


def _verdict(tmp_path, *entries):
    path = tmp_path / f"{uuid.uuid4().hex}.jsonl"  # a fresh transcript name: a block marker is kept per session
    path.write_text("\n".join(_lines(*entries)))
    return hook.verdict({"transcript_path": str(path)})


def test_the_ask_counts_only_for_the_current_turn(tmp_path):
    ask = {
        "type": "assistant",
        "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "AskUserQuestion"}]},
    }
    first = {"type": "user", "message": {"role": "user", "content": "one"}}
    second = {"type": "user", "message": {"role": "user", "content": [{"type": "text", "text": "two"}]}}
    final = {
        "type": "assistant",
        "message": {"role": "assistant", "content": [{"type": "text", "text": "Needs Noah: pick A or B"}]},
    }
    assert _verdict(tmp_path, first, ask, second, final)["decision"] == "block"
    assert _verdict(tmp_path, first, second, ask, final) is None


def test_the_turn_reader_skips_garbage_meta_and_non_dict_lines(tmp_path):
    meta = {"type": "user", "isMeta": True, "message": {"role": "user", "content": "caveat"}}
    final = {"type": "assistant", "message": {"role": "assistant", "content": "Needs Noah: pick A or B"}}
    path = tmp_path / "t.jsonl"
    path.write_text("\n".join(["not json", "[1]", *_lines(meta, final)]))
    assert hook.verdict({"transcript_path": str(path)})["decision"] == "block"


def test_verdict_blocks_even_when_stop_hook_is_active_unless_this_turn_was_blocked(tmp_path):
    path = tmp_path / "t.jsonl"
    path.write_text("\n".join(_lines({"type": "assistant", "message": {"content": "Needs Noah: pick A or B"}})))
    payload = {"transcript_path": str(path), "stop_hook_active": True, "session_id": "s-active"}
    assert hook.verdict(payload)["decision"] == "block"
    assert hook.verdict(payload) is None


def test_verdict_fails_open_on_a_missing_transcript_and_prefers_the_given_message():
    assert hook.verdict({"transcript_path": "/nonexistent/t.jsonl"}) is None
    assert hook.verdict({}) is None
    assert hook.verdict({"last_assistant_message": "Needs Noah: pick A or B"}) is None
    assert (
        hook.verdict({"transcript_path": "/nonexistent/t.jsonl", "last_assistant_message": "Needs Noah: pick A or B"})
        is None
    )


def test_verdict_prefers_the_given_message_when_the_transcript_reads(tmp_path):
    path = tmp_path / "t.jsonl"
    path.write_text("\n".join(_lines({"type": "assistant", "message": {"content": "all good"}})))
    blocked = hook.verdict({"transcript_path": str(path), "last_assistant_message": "Needs Noah: pick A or B"})
    assert blocked and blocked["decision"] == "block"


PAGE = "```\nQUEEN BOARD\n  repo  [C]  merge #551\n```\n"
OWN_BLOCK = "```\nQUEEN BOARD\n  Waits on you: merge #551 or close it?\n  Needs you: pick A or B\n```\n"
BOARD_FINAL = "Waits on you: merge #551, #553 and #550, approve the release-gate check, clarify #97."
BOARD_PAGE_FINAL = PAGE + BOARD_FINAL
WORK_FINAL = "Linked up. Needs Noah: merge #551 or revert?"


def _turn(tmp_path, prompt, final, skill=None):
    entries = [{"type": "user", "message": {"role": "user", "content": prompt}}]
    if skill:
        call = {"type": "tool_use", "name": "Skill", "input": {"skill": skill}}
        entries.append({"type": "assistant", "message": {"role": "assistant", "content": [call]}})
    entries.append({"type": "assistant", "message": {"role": "assistant", "content": final}})
    path = tmp_path / f"{uuid.uuid4().hex}.jsonl"  # a fresh transcript name: a block marker is kept per session
    path.write_text("\n".join(_lines(*entries)))
    return hook.verdict({"transcript_path": str(path)})


def _cortex_turn(tmp_path, skill, final):
    name = uuid.uuid4().hex
    (tmp_path / f"{name}.json").write_text("{}")
    prompt = {"role": "user", "content": [{"type": "text", "text": "go", "is_user_prompt": True}]}
    call = {
        "role": "assistant",
        "content": [{"type": "tool_use", "tool_use": {"name": "skill", "input": {"command": skill}}}],
    }
    text = {"role": "assistant", "content": [{"type": "text", "text": final}]}
    (tmp_path / f"{name}.history.jsonl").write_text("\n".join(_lines(prompt, call, text)))
    return hook.verdict({"transcript_path": str(tmp_path / f"{name}.json")})


@pytest.mark.parametrize(
    "prompt",
    [
        "<command-message>borg-link</command-message>\n<command-name>/borg-link</command-name>",
        "/borg-link --overview",
        "/borg-collective:borg-link",
    ],
)
def test_a_borg_link_paint_whose_waits_on_you_block_is_inside_the_fence_passes(tmp_path, prompt):
    assert not core.asks_for_decision(OWN_BLOCK)
    assert _turn(tmp_path, prompt, OWN_BLOCK) is None
    assert _turn(tmp_path, prompt, BOARD_PAGE_FINAL)["decision"] == "block"


@pytest.mark.parametrize("prompt", ["/borg-link --overview", "/borg-collective:borg-link"])
def test_a_borg_link_paint_turn_without_a_fenced_page_is_gated(tmp_path, prompt):
    assert _turn(tmp_path, prompt, BOARD_FINAL)["decision"] == "block"


@pytest.mark.parametrize("skill", ["borg-collective:borg-link", "borg-link"])
def test_a_borg_link_skill_call_exempts_only_the_fenced_block(tmp_path, skill):
    assert _turn(tmp_path, "what is going on", OWN_BLOCK, skill) is None
    assert _turn(tmp_path, "what is going on", BOARD_PAGE_FINAL, skill)["decision"] == "block"
    assert _turn(tmp_path, "what is going on", WORK_FINAL, skill)["decision"] == "block"
    assert _turn(tmp_path, "what is going on", BOARD_FINAL, skill)["decision"] == "block"


def test_another_skill_exempts_nothing(tmp_path):
    assert _turn(tmp_path, "plan it", BOARD_PAGE_FINAL, "borg-collective:borg-plan")["decision"] == "block"


@pytest.mark.parametrize("skill", ["borg-collective:borg-link-up", "borg-link-up"])
def test_a_borg_link_up_skill_call_exempts_nothing(tmp_path, skill):
    assert _turn(tmp_path, "save state", WORK_FINAL, skill)["decision"] == "block"
    assert _turn(tmp_path, "save state", BOARD_PAGE_FINAL, skill)["decision"] == "block"


def test_a_prompt_that_only_mentions_borg_link_is_still_gated(tmp_path):
    assert _turn(tmp_path, "please run /borg-link now", BOARD_PAGE_FINAL)["decision"] == "block"
    assert _turn(tmp_path, "please run /borg-link-up now", BOARD_FINAL)["decision"] == "block"


LINK_UP_FINAL = "Saved. Blockers: none. Waits on you: close or restate #97."


@pytest.mark.parametrize(
    "prompt",
    [
        "<command-message>borg-link-up</command-message>\n<command-name>/borg-link-up</command-name>",
        "/borg-link-up",
        "/borg-collective:borg-link-up now",
    ],
)
def test_a_borg_link_up_turn_is_gated_like_any_other(tmp_path, prompt):
    assert core.asks_for_decision(LINK_UP_FINAL)
    assert _turn(tmp_path, prompt, LINK_UP_FINAL)["decision"] == "block"
    assert _turn(tmp_path, prompt, BOARD_PAGE_FINAL)["decision"] == "block"


def test_a_borg_link_up_turn_that_asked_passes(tmp_path):
    ask = {"type": "tool_use", "name": "AskUserQuestion", "input": {"questions": []}}
    entries = [
        {"type": "user", "message": {"role": "user", "content": "/borg-link-up"}},
        {"type": "assistant", "message": {"role": "assistant", "content": [ask]}},
        {"type": "assistant", "message": {"role": "assistant", "content": LINK_UP_FINAL}},
    ]
    path = tmp_path / "t.jsonl"
    path.write_text("\n".join(_lines(*entries)))
    assert hook.verdict({"transcript_path": str(path)}) is None


def test_cortex_history_is_read_beside_the_metadata_document(tmp_path):
    (tmp_path / "c.json").write_text("{}")
    prompt = {"role": "user", "content": [{"type": "text", "text": "hi", "is_user_prompt": True}]}
    injected = {"role": "user", "content": [{"type": "text", "text": "context"}]}
    final = {"role": "assistant", "content": [{"type": "text", "text": "Waits on you: pick A or B"}]}
    (tmp_path / "c.history.jsonl").write_text("\n".join(_lines(prompt, injected, final)))
    assert hook.verdict({"transcript_path": str(tmp_path / "c.json")})["decision"] == "block"


@pytest.mark.parametrize("skill", ["borg-link", "borg-collective:borg-link"])
def test_a_cortex_borg_link_call_exempts_only_the_fenced_block(tmp_path, skill):
    assert _cortex_turn(tmp_path, skill, OWN_BLOCK) is None
    assert _cortex_turn(tmp_path, skill, BOARD_PAGE_FINAL)["decision"] == "block"
    assert _cortex_turn(tmp_path, skill, WORK_FINAL)["decision"] == "block"


@pytest.mark.parametrize("skill", ["borg-link-up", "borg-collective:borg-link-up", "borg-plan"])
def test_a_cortex_skill_call_for_another_skill_is_gated(tmp_path, skill):
    assert _cortex_turn(tmp_path, skill, BOARD_PAGE_FINAL)["decision"] == "block"
    assert _cortex_turn(tmp_path, skill, BOARD_FINAL)["decision"] == "block"


DECIDE_NOT_PAST = [
    "Decision needed: Merged #97 early; keep it or revert?",
    "Your call: Shipped A last week, roll back or keep?",
    "Awaiting your decision: ship A.",
    "Awaiting your call: the date",
    "Awaiting your approval: the plan",
    "Awaiting Noah's decision: ship A.",
    "Needs your decision: ship A.",
]


@pytest.mark.parametrize("text", DECIDE_NOT_PAST)
def test_a_past_tense_opening_does_not_hide_a_choice_or_a_decision_label(text):
    assert core.asks_for_decision(text)


@pytest.mark.parametrize(
    "text",
    ["Decide: shipped option A last week.", "Awaiting your review: rotate the token."],
)
def test_a_past_tense_report_without_a_cue_and_a_review_chore_pass(text):
    assert not core.asks_for_decision(text)


def test_a_compaction_summary_or_local_command_output_is_not_the_prompt(tmp_path):
    ask = {
        "type": "assistant",
        "message": {"role": "assistant", "content": [{"type": "tool_use", "name": "AskUserQuestion"}]},
    }
    prompt = {"type": "user", "message": {"role": "user", "content": "decide things"}}
    summary = {"type": "user", "isCompactSummary": True, "message": {"role": "user", "content": "This session..."}}
    output = {"type": "user", "message": {"role": "user", "content": "<local-command-stdout>ok</local-command-stdout>"}}
    side = {"type": "user", "isSidechain": True, "message": {"role": "user", "content": "sub prompt"}}
    final = {"type": "assistant", "message": {"role": "assistant", "content": "Waits on you: pick A or B"}}
    for between in (summary, output, side):
        assert _verdict(tmp_path, prompt, ask, between, final) is None


EMPHASIZED_LABELS = [
    "Done.\n\n**Needs Noah:**\n- #97, close or restate scope\n- #98, merge or wait",
    "Done.\n\n**Waits on you:**\n- #97, close or restate scope",
    "Done.\n\n- **Needs you:**\n  - #97, close or restate scope",
    "Done.\n\n__Needs Noah:__\n- #97, close or restate scope",
    "Done.\n\n*Needs Noah:*\n- #97, close or restate scope",
    "Done.\n\n### **Needs Noah:**\n- #97, close or restate scope",
    "1. **Decision needed:** merge #97 or close it",
    "Done. **Waits on you:** merge #97 or close it",
    "Waits on you (2):\n- #97, close or restate scope\n- #98, merge or wait",
    "**Waits on you (2):**\n- #97, close or restate scope",
    "**Needs Noah** (3):\n- #97, close or restate scope",
    "## Needs Noah (2)\n- #97, close or restate scope",
    "Needs your review:\n- #97, merge or wait",
    "**Needs your review:** merge #97 or hold it",
]


@pytest.mark.parametrize("text", EMPHASIZED_LABELS)
def test_a_label_inside_markdown_emphasis_or_with_a_count_is_detected(text):
    assert core.asks_for_decision(text)


NOT_REQUESTS = [
    "Shipped.\n\nDecision needed: no",
    "Shipped.\n\nDecision needed: No.",
    "Shipped.\n\n**Decision needed:** none",
    "Shipped.\n\n**Waits on you:** nothing",
    "Shipped.\n\n**Needs Noah:** none yet",
    "Shipped.\n\n**Needs Noah:**\n- none",
    "Needs your review: rotate the demo token.",
    "**Needs your review:** rotate the demo token.",
    "What you asked:\n- Why did CI fail?\n- Did the deploy run?",
    "**You asked:**\n1. Why did CI fail?\n2. Did the deploy run?",
    "Your questions:\n- Why did CI fail?\n- Did the deploy run?",
    "Recap of the questions you asked:\n\n- Why did CI fail?\n- Did the deploy run?",
]


@pytest.mark.parametrize("text", NOT_REQUESTS)
def test_a_negative_answer_a_chore_or_a_recap_of_the_users_questions_passes(text):
    assert not core.asks_for_decision(text)


def test_a_question_list_after_a_recap_does_not_hide_a_second_list_of_questions():
    text = "What you asked:\n- Why did CI fail?\n- Did the deploy run?\n\nAnd for you:\n- Close #97?\n- Merge #101?"
    assert core.asks_for_decision(text)


# Round 4 (PR 553): closed-out reports, "decide whether", a choice after a none-word, question items, bare labels over
# paragraphs, and request words that end in -ed.
CLOSED_OUT_REPORTS = [
    "Open questions: all resolved.",
    "Open questions: zero.",
    "Your call: already handled in #12.",
    "Decision needed: only if CI fails again.",
    "To decide: the team picked option A in #12 last week.",
    "Open questions: no open questions remain.",
    "Waits on you: none, all merged or closed.",
    "## Open questions\n\nThe team settled them in #12.",
]


@pytest.mark.parametrize("text", CLOSED_OUT_REPORTS)
def test_a_label_with_closed_out_content_is_a_report_not_a_request(text):
    assert not core.asks_for_decision(text)


ROUND_4_REQUESTS = [
    "Decide whether to merge #12 or close it.",
    "Done. You should decide whether to merge #12 or close it.",
    "- Please decide which of #12 and #13 ships first.",
    "Decide: Nothing else blocks #12; merge now or wait for review?",
    "Decide: none of these block #12, merge now?",
    "1. Should I merge #12? Recommended: yes\n2. Should I close #13? Recommended: no",
    "**Decision needed:**\nMerge #12 now, then cut the release.",
    "## Open questions\n\nWhich name does #12 ship under.",
    "Your call: Recommended option is to merge #12; B is to close it.",
    "Decide: Proposed fix is in #97.",
    "Your call: Suggested plan is to close #97.",
]


@pytest.mark.parametrize("text", ROUND_4_REQUESTS)
def test_the_round_4_phrasings_are_detected(text):
    assert core.asks_for_decision(text)


@pytest.mark.parametrize(
    "text",
    [
        "I decided whether to merge #12 and did.",
        "We decide which of #12 and #13 ships first in the weekly sync.",
        "Decided: merge #12.",
        "- see https://x.test/a?b=1 for the log\n- and https://x.test/c?d=2",
    ],
)
def test_a_report_that_only_resembles_a_round_4_phrasing_passes(text):
    assert not core.asks_for_decision(text)


def test_the_asked_text_covers_the_header_the_option_labels_and_the_descriptions():
    questions = [{"question": "Q?", "header": "Merge #12", "options": [{"label": "Do #13", "description": "see #14"}]}]
    text = core.ask_text(questions)
    assert all(ref in text for ref in ("#12", "#13", "#14"))
    assert core.ask_text([{"question": "only"}, "garbage", {"options": ["x", {"label": "L"}]}]).split() == ["only", "L"]


def test_refs_are_counted_in_decision_lines_only():
    final = "Merged #10 earlier. Decide: #12 merge or close?\n\nAlso fixed #11."
    assert core.uncovered(final, "Merge or close #12?") == []
    assert core.uncovered("Decide: #12 merge or close?", "Merge #13?") == ["#12"]
    final = "Needs Noah: #98, #99 merge or close; https://github.com/o/r/pull/100"
    assert core.uncovered(final, "noah/repo#98 and #100") == ["#99"]
    assert core.uncovered("nothing to say", "Merge #13?") == []


@pytest.mark.parametrize(
    "final",
    [
        "Needs Noah: pick the release name or hold",
        "Waits on you: rename the repo or hold",
        "Needs you: pick the release name?",
    ],
)
def test_a_decision_line_with_no_ref_and_no_match_to_the_ask_is_unasked(final):
    ask = "Close or restate noah-goodrich/borg-collective#97? It blocks the 0.9.13 board."
    gaps = core.uncovered(final, ask)
    assert gaps
    assert not any(gap.startswith("#") for gap in gaps)


@pytest.mark.parametrize(
    "final",
    [
        "Needs Noah: the question above, pending.",
        "Needs Noah: whether to close or restate the board blocker",
        "Waits on you: see the question I asked.",
        "Your call.",
        "Decide: A or B (the card is open).",
    ],
)
def test_a_decision_line_that_points_at_or_restates_the_ask_is_covered(final):
    ask = "Close or restate noah-goodrich/borg-collective#97? It blocks the 0.9.13 board."
    assert core.uncovered(final, ask) == []


def test_a_fenced_waits_on_you_block_is_never_judged_and_the_prose_around_it_is():
    assert not core.asks_for_decision(OWN_BLOCK)
    assert not core.asks_for_decision("```\nQUEEN BOARD\n  Needs Noah: pick A or B\n```\nNext: merge #551.")
    for beside in (
        "Needs you: merge #12 or close?",
        "Waits on you: merge #551, approve the release-gate check.",
        "Decide: A or B",
        "Decide whether to merge #12.",
        "- Close #97?\n- Merge #101?",
    ):
        assert core.asks_for_decision(PAGE + beside), beside


def test_a_borg_link_turn_judges_what_is_outside_the_fence(tmp_path):
    assert _turn(tmp_path, "/borg-link", PAGE + "Decide: A or B")["decision"] == "block"
    assert _turn(tmp_path, "/borg-link", PAGE + "Done. Decide whether to merge #12.")["decision"] == "block"
    assert _turn(tmp_path, "/borg-link", "```bash echo hi```\nWaits on you: pick A or B")["decision"] == "block"
    assert _turn(tmp_path, "/borg-link", PAGE + BOARD_FINAL)["decision"] == "block"
    assert _turn(tmp_path, "/borg-link", PAGE + "Needs you: merge #12 or close?")["decision"] == "block"
    assert _turn(tmp_path, "/borg-link", OWN_BLOCK) is None


# Round 6 (PR 553): refinements that keep each pattern and stop it blocking a report.
@pytest.mark.parametrize(
    "text",
    [
        "- Does CI pass? Yes, all five checks are green.\n- Is the head pushed? Yes, abc123 matches.",
        "1. Merged #12? Yes\n2. Closed #13? Yes",
        "- Is it green? No, two checks failed.\n- Did it ship? Done, in #12.",
    ],
)
def test_an_answered_question_list_is_a_report(text):
    assert not core.asks_for_decision(text)


@pytest.mark.parametrize(
    "text",
    [
        "1. Should I merge #12? Recommended: yes\n2. Should I close #13? Recommended: no",
        "- Merge #12?\n- Close #13?",
        "- Does CI pass? Yes. Merge #12 now?\n- Close #13?",
    ],
)
def test_an_unanswered_question_list_still_asks(text):
    assert core.asks_for_decision(text)


@pytest.mark.parametrize(
    "text",
    [
        "Plan:\n1. Read the diff.\n2. Decide whether the fix belongs in core or hook.\n3. Ship.",
        "1. Read the diff.\n2. Decide whether the fix belongs in core or hook.\n3. Run the tests.",
    ],
)
def test_a_decide_step_in_the_models_own_plan_is_not_a_request(text):
    assert not core.asks_for_decision(text)


@pytest.mark.parametrize(
    "text",
    [
        "Decide whether to merge #12 or close it.",
        "Done. You should decide whether to merge #12 or close it.",
        "Steps:\n1. Read the diff.\n2. Please decide whether to merge #12.",
        "- Decide whether to merge #12 or close it.\n- Merge #13.",
    ],
)
def test_a_decide_request_outside_the_models_own_plan_still_asks(text):
    assert core.asks_for_decision(text)


def test_a_research_paragraph_under_open_questions_is_a_report():
    unknown = "How the cache behaves under load is unknown; the eval will measure it."
    assert not core.asks_for_decision("## Open questions\n\n" + unknown)
    assert not core.asks_for_decision("Open questions: " + unknown)
    assert core.asks_for_decision("## Open questions\n\n" + unknown + " Merge #12 or hold?")
    assert core.asks_for_decision("## Open questions\n\nWhich name does #12 ship under.")


@pytest.mark.parametrize("ask", ["Merge PR 98?", "Merge PR #98?", "Merge pull 98?", "Merge issue 98?", "Merge o/r#98?"])
def test_every_ref_form_in_an_ask_covers_the_same_ref(ask):
    assert core.uncovered("Needs Noah: #98 merge or close", ask) == []
    assert core.uncovered("Needs Noah: #99 merge or close", ask) == ["#99"]


@pytest.mark.parametrize("prose", ["pull 5 more rows", "PR 2 of 3", "retry the issue 3 times"])
def test_a_number_in_prose_after_a_word_form_names_no_ref(prose):
    ask = "Merge #101? It is the last open PR."
    assert core.uncovered("Needs Noah: merge #101 or close it (" + prose + ")", ask) == []
    assert core.uncovered("Needs Noah: merge #101 or close it. And " + prose + " (#101)", ask) == []


# Round 8 (PR 553): a Chores: label is exempt, and a word-form ref in a message is covered by the ask, never a gap.
CHORE_LINE = "rotate the demo token (#560), confirm the DNS record or renew the cert"


def test_a_chore_line_under_the_chores_label_blocks_nothing():
    assert not core.asks_for_decision("Chores: " + CHORE_LINE)
    assert not core.asks_for_decision("**Chores (2):** " + CHORE_LINE)
    assert not core.asks_for_decision("Chores:\n- rotate the demo token (#560)\n- confirm the DNS record or renew it")
    assert core.uncovered(PAGE + "Chores: " + CHORE_LINE, "Merge #551?") == []
    questions = "- renew the staging cert (#560)?\n- confirm the DNS record?"
    assert core.asks_for_decision(questions)
    assert core.asks_for_decision("Needs you:\n" + questions)


# Round 9 (PR 553): the exemption covers exactly what its docs say; a decision cannot hide under it.
@pytest.mark.parametrize(
    "final",
    [
        "Chores: rotate the token. Needs you: merge #12 or close?",
        "Chores:\n- rotate token\n\n1. Merge #12?\n2. Close #13?",
        "Chores:\nrotate the token.\nMerge #12 or close it, your call?",
        "Chores: merge #12 or close it?",
        "Chores:\n```\nlog\n```\n- Merge #12?\n- Close #13?",
        "Chores:\n- rotate the demo token (#560)\n- confirm the DNS record or renew it?",
        "Chores:\n- renew the staging cert (#560)?\n- confirm the DNS record?",
    ],
)
def test_a_decision_cannot_hide_under_the_chores_label(final):
    assert core.asks_for_decision(final)
    assert core.uncovered(final, "Merge #551?") != []


@pytest.mark.parametrize(
    "final",
    [
        "Chores: rotate the token (#560), renew the cert or the DNS record.",
        "Chores:\n- rotate token (#560)\n- renew the cert or the DNS record\nDone.",
        "Chores:\n- confirm the DNS record? Yes, renewed.",
        "Rotate it. Chores: here is not a label, and nothing here asks.",
    ],
)
def test_a_chore_that_asks_nothing_stays_exempt(final):
    assert not core.asks_for_decision(final)


def test_a_chores_label_mid_sentence_exempts_nothing():
    assert core.asks_for_decision("Done. Waits on you: merge #12 or close it, plus the Chores: rotate the token")


@pytest.mark.parametrize("label", ["Needs you: ", "Waits on you: ", "Decide: "])
def test_the_same_chore_line_under_any_other_label_still_blocks(label):
    assert core.asks_for_decision(label + CHORE_LINE)
    assert core.uncovered(PAGE + label + CHORE_LINE, "Merge #551?") == ["#560"]


def test_a_chore_line_with_no_label_is_no_decision_as_before():
    assert not core.asks_for_decision(CHORE_LINE)


def test_the_chores_exemption_covers_its_own_block_only():
    final = "Chores:\n- rotate the demo token (#560)\n\nDecide: merge #12 or close?"
    assert core.uncovered(final, "Merge #551?") == ["#12"]
    assert core.uncovered("Chores: rotate the token (#560).\nNeeds you: merge #12 or close?", "Merge #551?") == ["#12"]


@pytest.mark.parametrize(
    "final",
    [
        "Needs Noah: pull 98 adds the retry wrapper to the sync loop; merge or close?",
        "Needs Noah: PR 98 (retry wrapper for sync loop), merge or close?",
        "Waits on you: issue 98, close or restate the scope?",
    ],
)
def test_a_word_form_ref_in_a_message_is_covered_when_it_was_asked(final):
    assert core.uncovered(final, "Should #98 merge or close?") == []
    assert core.uncovered(final, "Should #99 merge or close?") != []


def test_an_unasked_hash_ref_still_blocks_beside_an_asked_word_form():
    assert core.uncovered("Needs Noah: pull 98, and #99 merge or close?", "Merge #98?") == ["#99"]
    assert core.uncovered("Needs Noah: #98 merge or close?", "Merge #99?") == ["#98"]


# The page /borg-link paints (SKILL.md step 2): a fenced block with its Waits on you list, a plain restatement of the
# decisions the turn asked, and the chores on a Chores: line.
PAINT = (
    "```\nQUEEN BOARD\n  Waits on you (4)\n    merge #551 or close it\n    rotate the demo token (#560)\n"
    "    confirm the release-gate check #550\n```\n"
    "Waits on you: merge #551 or close it, approve #553 and the release-gate check #550, close or restate #97.\n"
    "Chores: rotate the demo token (#560), confirm the staging DNS record or renew the cert.\n"
    "Next: merge #551."
)
PAINT_ASK = "Merge #551 or close it? #553 and #550 release-gate check approve? Close or restate #97?"


def test_a_real_borg_link_paint_with_its_decisions_asked_and_its_chores_labelled_passes():
    assert core.uncovered(PAINT, PAINT_ASK) == []
    assert core.uncovered(PAINT, "Merge #551?") == ["#550", "#553", "#97"]
