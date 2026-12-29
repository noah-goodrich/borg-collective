"""Files under a project directory that are not transcripts (a session's saved tool output, workflow scripts and
metadata) must pass the recall deny hook; one rule covers the false positives that eight retro PRs patched singly."""

from __future__ import annotations

from pathlib import Path
from typing import Any

import pytest

from borg_core.recall import deny, usage

P = "/Users/me/.claude/projects/-x"


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("HOME", str(tmp_path / "home"))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    for name in (deny.ENV_SWITCH, usage.ENV_ORIGIN, "CLAUDE_CODE_ENTRYPOINT"):
        monkeypatch.delenv(name, raising=False)


def _decide(tool: str, tool_input: dict[str, Any]) -> int:
    payload = {"tool_name": tool, "tool_input": tool_input, "session_id": "s1", "cwd": "/work"}
    return deny.decide(payload)


PASS_CASES = [
    ("Bash", {"command": f"cat {P}/abc/tool-results/out.txt"}),
    ("Bash", {"command": f"tail -n 1 ~/.claude/projects/-x/abc-123/tool-results/b1.txt"}),
    ("Bash", {"command": f"sed -n '36,175p' {P}/8ecd/tool-results/bhtfdkkut.txt"}),
    ("Bash", {"command": f"grep -n foo {P}/8ecd/tool-results/b1.txt | head"}),
    ("Bash", {"command": f"sed -n '1,9p' ~/.claude/projects/-x/abc/tool-results/b1.txt | grep -E '^[+]'"}),
    ("Bash", {"command": f"sed -n '40,200p' {P}/s1/tool-results/b0ukorxmi.txt | head -c 6000"}),
    ("Bash", {"command": f"sed -n '/a/,/b/p' {P}/28c8/tool-results/bnqx95m3r.txt | cut -c1-520 | head -40"}),
    ("Bash", {"command": f"grep -vE '^x' {P}/abc-123/tool-results/b1.txt | cut -c1-700 | sed -n '1,75p'"}),
    ("Bash", {"command": f"grep -o 'pat[0-9]*' {P}/<session-uuid>/tool-results/<id>.txt | sort -u | head -5"}),
    ("Bash", {"command": f"grep -n -E 'phase' {P}/abc/workflows/scripts/wf.js"}),
    ("Bash", {"command": f'grep -ho \'"label":"[^"]*"\' {P}/abc/workflows/wf_1/agent-a.meta.json'}),
    ("Read", {"file_path": f"{P}/s1/tool-results/b0ukorxmi.txt"}),
    ("Read", {"file_path": f"{P}/abc/workflows/scripts/wf.js"}),
    ("Grep", {"pattern": "x", "path": f"{P}/abc/tool-results"}),
    ("Grep", {"pattern": "x", "path": f"{P}/8ecd/tool-results/b1.txt"}),
]

DENY_CASES = [
    ("Bash", {"command": f"cat {P}/s.jsonl"}),
    ("Bash", {"command": f'find {P} -name "agent-abc*"'}),
    ("Bash", {"command": f'find /Users/me/.claude/projects -name "agent-abc*"'}),
    ("Bash", {"command": f"cat {P}/abc/tool-results/../../s.jsonl"}),
    ("Bash", {"command": f"cat {P}/abc/tool-results/../s.jsonl"}),
    ("Bash", {"command": f"cat {P}/abc/subagents/agent-1.jsonl"}),
    ("Read", {"file_path": f"{P}/abc/tool-results/../../s.jsonl"}),
    ("Grep", {"pattern": "x", "path": f"{P}/abc/tool-results/.."}),
    ("Grep", {"pattern": "x", "path": f"{P}/abc"}),
]


@pytest.mark.parametrize(("tool", "tool_input"), PASS_CASES)
def test_non_transcript_files_pass(tool: str, tool_input: dict[str, Any]) -> None:
    assert _decide(tool, tool_input) == 0


@pytest.mark.parametrize(("tool", "tool_input"), DENY_CASES)
def test_transcripts_and_climb_outs_are_still_denied(tool: str, tool_input: dict[str, Any]) -> None:
    assert _decide(tool, tool_input) == 2
