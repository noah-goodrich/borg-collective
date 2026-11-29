"""Tier 1: the decision gate's detector and transcript reader, no model and no network."""

import json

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


def test_read_turn_scopes_the_ask_to_the_current_turn():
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
    assert hook.read_turn(_lines(first, ask, second, final)) == ("Needs Noah: pick A or B", False)
    assert hook.read_turn(_lines(first, second, ask, final)) == ("Needs Noah: pick A or B", True)


def test_read_turn_skips_garbage_meta_and_non_dict_lines():
    meta = {"type": "user", "isMeta": True, "message": {"role": "user", "content": "caveat"}}
    final = {"type": "assistant", "message": {"role": "assistant", "content": "plain string"}}
    assert hook.read_turn(["not json", "[1]", *_lines(meta, final)]) == ("plain string", False)


def test_verdict_passes_when_stop_hook_is_active(tmp_path):
    path = tmp_path / "t.jsonl"
    path.write_text("\n".join(_lines({"type": "assistant", "message": {"content": "Needs Noah: pick A or B"}})))
    assert hook.verdict({"transcript_path": str(path), "stop_hook_active": True}) is None
    blocked = hook.verdict({"transcript_path": str(path)})
    assert blocked and blocked["decision"] == "block"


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


BOARD_FINAL = "Waits on you: merge #551, #553 and #550, approve the release-gate check, clarify #97."


@pytest.mark.parametrize(
    "prompt",
    [
        "<command-message>borg-link</command-message>\n<command-name>/borg-link</command-name>",
        "/borg-link --overview",
        "/borg-collective:borg-link",
    ],
)
def test_a_borg_link_paint_turn_passes(tmp_path, prompt):
    path = tmp_path / "t.jsonl"
    entries = [
        {"type": "user", "message": {"role": "user", "content": prompt}},
        {"type": "assistant", "message": {"role": "assistant", "content": BOARD_FINAL}},
    ]
    path.write_text("\n".join(_lines(*entries)))
    assert core.asks_for_decision(BOARD_FINAL)
    assert hook.verdict({"transcript_path": str(path)}) is None


def test_a_turn_that_invoked_the_borg_link_or_link_up_skill_passes(tmp_path):
    def run(skill):
        call = {"type": "tool_use", "name": "Skill", "input": {"skill": skill}}
        entries = [
            {"type": "user", "message": {"role": "user", "content": "what is going on"}},
            {"type": "assistant", "message": {"role": "assistant", "content": [call]}},
            {"type": "assistant", "message": {"role": "assistant", "content": BOARD_FINAL}},
        ]
        path = tmp_path / f"{skill.replace(':', '_')}.jsonl"
        path.write_text("\n".join(_lines(*entries)))
        return hook.verdict({"transcript_path": str(path)})

    assert run("borg-collective:borg-link") is None
    assert run("borg-link") is None
    assert run("borg-collective:borg-link-up") is None
    assert run("borg-link-up") is None
    assert run("borg-collective:borg-plan")["decision"] == "block"


def test_a_prompt_that_only_mentions_borg_link_is_still_gated(tmp_path):
    path = tmp_path / "t.jsonl"
    entries = [
        {"type": "user", "message": {"role": "user", "content": "please run /borg-link-up now"}},
        {"type": "assistant", "message": {"role": "assistant", "content": BOARD_FINAL}},
    ]
    path.write_text("\n".join(_lines(*entries)))
    assert hook.verdict({"transcript_path": str(path)})["decision"] == "block"


def test_cortex_history_is_read_beside_the_metadata_document(tmp_path):
    (tmp_path / "c.json").write_text("{}")
    prompt = {"role": "user", "content": [{"type": "text", "text": "hi", "is_user_prompt": True}]}
    injected = {"role": "user", "content": [{"type": "text", "text": "context"}]}
    final = {"role": "assistant", "content": [{"type": "text", "text": "Waits on you: pick A or B"}]}
    (tmp_path / "c.history.jsonl").write_text("\n".join(_lines(prompt, injected, final)))
    assert hook.verdict({"transcript_path": str(tmp_path / "c.json")})["decision"] == "block"


LINK_UP_FINAL = "Saved. Blockers: none. Waits on you: close or restate #97."


@pytest.mark.parametrize(
    "prompt",
    [
        "<command-message>borg-link-up</command-message>\n<command-name>/borg-link-up</command-name>",
        "/borg-link-up",
        "/borg-collective:borg-link-up now",
    ],
)
def test_a_borg_link_up_turn_passes(tmp_path, prompt):
    path = tmp_path / "t.jsonl"
    entries = [
        {"type": "user", "message": {"role": "user", "content": prompt}},
        {"type": "assistant", "message": {"role": "assistant", "content": LINK_UP_FINAL}},
    ]
    path.write_text("\n".join(_lines(*entries)))
    assert core.asks_for_decision(LINK_UP_FINAL)
    assert hook.verdict({"transcript_path": str(path)}) is None


@pytest.mark.parametrize("skill", ["borg-link", "borg-collective:borg-link-up"])
def test_a_cortex_skill_call_exempts_the_turn(tmp_path, skill):
    (tmp_path / "c.json").write_text("{}")
    prompt = {"role": "user", "content": [{"type": "text", "text": "go", "is_user_prompt": True}]}
    call = {
        "role": "assistant",
        "content": [{"type": "tool_use", "tool_use": {"name": "skill", "input": {"command": skill}}}],
    }
    final = {"role": "assistant", "content": [{"type": "text", "text": BOARD_FINAL}]}
    (tmp_path / "c.history.jsonl").write_text("\n".join(_lines(prompt, call, final)))
    assert hook.verdict({"transcript_path": str(tmp_path / "c.json")}) is None


def test_a_cortex_skill_call_for_another_skill_is_gated(tmp_path):
    (tmp_path / "c.json").write_text("{}")
    prompt = {"role": "user", "content": [{"type": "text", "text": "go", "is_user_prompt": True}]}
    call = {
        "role": "assistant",
        "content": [{"type": "tool_use", "tool_use": {"name": "skill", "input": {"command": "borg-plan"}}}],
    }
    final = {"role": "assistant", "content": [{"type": "text", "text": BOARD_FINAL}]}
    (tmp_path / "c.history.jsonl").write_text("\n".join(_lines(prompt, call, final)))
    assert hook.verdict({"transcript_path": str(tmp_path / "c.json")})["decision"] == "block"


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
    assert hook.read_turn(_lines(prompt, ask, summary, final)) == ("Waits on you: pick A or B", True)
    assert hook.read_turn(_lines(prompt, ask, output, final)) == ("Waits on you: pick A or B", True)
    assert hook.read_turn(_lines(prompt, ask, side, final)) == ("Waits on you: pick A or B", True)
