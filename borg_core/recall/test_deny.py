"""Tier 1 tests for the recall deny hook's decision (AC 8): every pass and deny case, the override, the log rows."""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from borg_core.recall import archive, deny, usage


@pytest.fixture(autouse=True)
def _env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    home = tmp_path / "home"
    home.mkdir()
    monkeypatch.setenv("HOME", str(home))
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    monkeypatch.setenv("CLAUDE_CONFIG_DIR", str(tmp_path / "config"))
    for name in (deny.ENV_SWITCH, usage.ENV_ORIGIN, "CLAUDE_CODE_ENTRYPOINT"):
        monkeypatch.delenv(name, raising=False)
    return home


def _payload(tool: str, tool_input: dict[str, Any], **extra: Any) -> dict[str, Any]:
    return {
        "tool_name": tool,
        "tool_input": tool_input,
        "session_id": "s1",
        "cwd": "/work",
        "transcript_path": "/t/s1.jsonl",
        **extra,
    }


def _rows(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()] if path.exists() else []


JSONL = "~/.claude/projects/-Users-me-dev-x/abc.jsonl"


@pytest.mark.parametrize(
    ("tool", "tool_input"),
    [
        ("Bash", {"command": f"grep -r cairn {JSONL}"}),
        ("Bash", {"command": "rg cairn ~/.claude/projects"}),
        ("Bash", {"command": 'find $HOME/.claude/projects -name "*.jsonl" | head'}),
        ("Bash", {"command": "cd /tmp && cat /Users/me/.claude/projects/-x/s.jsonl"}),
        ("Bash", {"command": "jq . ${CLAUDE_CONFIG_DIR}/projects/-x/s.jsonl"}),
        ("Bash", {"command": 'bash -c "grep foo ~/.claude/projects/-x/s.jsonl"'}),
        ("Bash", {"command": "python3 -c \"open('/Users/me/.claude/projects/-x/s.jsonl')\""}),
        ("Bash", {"command": "ls ~/.claude/projects && grep x ~/.claude/projects/-x/s.jsonl"}),
        ("Bash", {"command": "rg x ~/.local/state/borg/transcripts"}),
        ("Bash", {"command": "cd ~/.claude/projects && cat -x/s.jsonl"}),
        ("Bash", {"command": "ls ~/.claude/projects | xargs cat"}),
        ("Bash", {"command": "echo $(cat ~/.claude/projects/-x/s.jsonl)"}),
        ("Read", {"file_path": "/Users/me/.claude/projects/-x/s.jsonl"}),
        ("Read", {"file_path": "~/.local/state/borg/transcripts/-x/s.jsonl@123"}),
        ("Grep", {"pattern": "cairn", "path": "/Users/me/.claude/projects"}),
        ("Grep", {"pattern": "cairn", "path": "/Users/me/.claude/projects/-x", "glob": "*.jsonl"}),
        ("Glob", {"pattern": "/Users/me/.claude/projects/**/*.jsonl"}),
        ("Glob", {"pattern": "**/*.jsonl", "path": "/Users/me/.claude/projects"}),
        ("Glob", {"pattern": "*", "path": "/Users/me/.local/state/borg/transcripts"}),
    ],
)
def test_main_session_call_naming_a_transcript_is_denied_with_the_commands(
    tool: str, tool_input: dict[str, Any], capsys: pytest.CaptureFixture[str]
) -> None:
    assert deny.decide(_payload(tool, tool_input)) == 2
    err = capsys.readouterr().err
    assert 'borg recall "<terms>"' in err
    assert "borg recall show <pointer>" in err


def test_the_configured_source_root_and_the_real_archive_dir_are_denied() -> None:
    source = archive.source_root() / "-x" / "s.jsonl"
    assert deny.decide(_payload("Read", {"file_path": str(source)})) == 2
    assert deny.decide(_payload("Bash", {"command": f"head {archive.archive_dir()}/-x/s.jsonl@9"})) == 2


@pytest.mark.parametrize(
    ("tool", "tool_input"),
    [
        ("Bash", {"command": "borg recall 'cairn retire'"}),
        ("Bash", {"command": f"borg recall purge --dry-run {JSONL}"}),
        ("Bash", {"command": f"/Users/me/.claude/bin/borg recall show {JSONL}"}),
        ("Bash", {"command": f"drone exec x -- grep a {JSONL}"}),
        ("Bash", {"command": "git commit -q -m 'doc ~/.claude/projects/**.jsonl grep'"}),
        ("Bash", {"command": "ls ~/.claude/projects"}),
        ("Bash", {"command": "rm -f ~/.claude/projects/-x/old.txt"}),
        ("Bash", {"command": "grep -r foo ~/.claude/projects/-x/memory/"}),
        ("Bash", {"command": "grep -r foo src/"}),
        ("Bash", {"command": "cat docs/borg/transcripts.md"}),
        ("Read", {"file_path": "/Users/me/.claude/projects/-x/memory/MEMORY.md"}),
        ("Read", {"file_path": "/Users/me/dev/repo/README.md"}),
        ("Grep", {"pattern": "x", "path": "/Users/me/.claude/projects/-x/memory"}),
        ("Grep", {"pattern": ".claude/projects", "path": "/Users/me/dev/repo"}),
        ("Glob", {"pattern": "**/*.py", "path": "/Users/me/dev/repo"}),
        ("Write", {"file_path": JSONL}),
    ],
)
def test_other_calls_pass(tool: str, tool_input: dict[str, Any]) -> None:
    assert deny.decide(_payload(tool, tool_input)) == 0
    assert _rows(usage.usage_path()) == []


@pytest.mark.parametrize("agent_type", ["borg-collective:borg-nanoprobe", "borg-scout", "Explore"])
def test_any_payload_with_an_agent_type_passes_and_logs_nothing(agent_type: str) -> None:
    payload = _payload("Bash", {"command": f"grep a {JSONL}"}, agent_type=agent_type)
    assert deny.decide(payload) == 0
    assert _rows(usage.usage_path()) == []


def test_a_search_with_no_path_checks_the_cwd(_env: Path) -> None:
    under = str(archive.source_root() / "-x")
    assert deny.decide(_payload("Glob", {"pattern": "**/*.jsonl"}, cwd=under)) == 2
    assert deny.decide(_payload("Grep", {"pattern": "x"}, cwd=under)) == 2
    assert deny.decide(_payload("Grep", {"pattern": "x"}, cwd="/Users/me/dev/repo")) == 0


def test_non_dict_payload_and_malformed_input_allow() -> None:
    assert deny.decide(["x"]) == 0
    assert deny.decide({"tool_name": "Bash", "tool_input": "x"}) == 0
    assert deny.decide({"tool_name": "Bash", "tool_input": {"command": 5}}) == 0


def test_a_deny_logs_a_usage_event_without_the_command_and_a_miss_row_with_it() -> None:
    command = f"grep SECRET-TERM {JSONL}"
    assert deny.decide(_payload("Bash", {"command": command})) == 2
    (event,) = _rows(usage.usage_path())
    assert (event["ev"], event["tool"], event["session_id"], event["origin"]) == ("deny", "Bash", "s1", "organic")
    assert "SECRET-TERM" not in json.dumps(event)
    assert "override" not in event
    (miss,) = _rows(usage.misses_path())
    assert (miss["kind"], miss["target"]) == ("deny", command)
    assert (miss["cwd"], miss["transcript_path"]) == ("/work", "/t/s1.jsonl")
    assert miss["origin"] == "organic"
    assert miss["signature"]


def test_the_env_switch_allows_and_logs_deny_with_override_true() -> None:
    payload = _payload("Read", {"file_path": "/Users/me/.claude/projects/-x/s.jsonl"})
    assert deny.decide(payload, env={deny.ENV_SWITCH: "0"}) == 0
    (event,) = _rows(usage.usage_path())
    assert (event["ev"], event["override"]) == ("deny", True)
    (miss,) = _rows(usage.misses_path())
    assert miss["kind"] == "override"


@pytest.mark.parametrize("prefix", ["BORG_RECALL_DENY=0 ", "export BORG_RECALL_DENY=0; ", "env BORG_RECALL_DENY=0 "])
def test_a_command_text_prefix_does_not_bypass_the_block(prefix: str) -> None:
    payload = _payload("Bash", {"command": f"{prefix}grep a {JSONL}"})
    assert deny.decide(payload, env={}) == 2
    assert [r["ev"] for r in _rows(usage.usage_path())] == ["deny"]
    assert "override" not in _rows(usage.usage_path())[0]


@pytest.mark.parametrize("value", ["1", "", "off"])
def test_only_the_exact_value_zero_overrides(value: str) -> None:
    payload = _payload("Read", {"file_path": "/Users/me/.claude/projects/-x/s.jsonl"})
    assert deny.decide(payload, env={deny.ENV_SWITCH: value}) == 2


def test_the_deny_stands_when_logging_raises(monkeypatch: pytest.MonkeyPatch) -> None:
    def boom(**_kwargs: Any) -> None:
        raise RuntimeError("disk")

    monkeypatch.setattr(usage, "log_deny", boom)
    assert deny.decide(_payload("Read", {"file_path": "/Users/me/.claude/projects/-x/s.jsonl"})) == 2


@pytest.mark.parametrize(
    "command",
    [
        'grep -rn ".claude/projects" borg_core hooks',
        "grep -rn '.claude/projects' /Users/someone/dev/repo/hooks",
        "ls /Users/someone/.claude/projects/-x/ | head",
        "ls ~/.local/state/borg/transcripts | head",
        "ls /Users/someone/.claude/projects/ | wc -l",
        'bash -c "grep -rn .claude/projects repo/hooks"',
    ],
)
def test_a_string_or_a_path_in_another_segment_is_not_a_transcript_read(command: str) -> None:
    assert deny.decide(_payload("Bash", {"command": command})) == 0
    assert _rows(usage.usage_path()) == []


@pytest.mark.parametrize(
    "command",
    [
        "grep -r foo /Users/someone/.claude/projects/",
        "cat /Users/someone/.claude/projects/-x/abc.jsonl",
        "rg foo /Users/someone/.claude/projects/-x | head",
        "grep -r foo ~/.local/state/borg/transcripts/",
        "cat $HOME/.local/state/borg/transcripts/-x/s.jsonl@1",
        "rg foo ~/.local/state/borg/transcripts/-x | head",
        "echo hi | xargs cat ~/.claude/projects/-x/s.jsonl",
    ],
)
def test_a_reader_and_a_transcript_path_in_one_segment_is_denied(command: str) -> None:
    assert deny.decide(_payload("Bash", {"command": command})) == 2


@pytest.mark.parametrize(
    "command",
    [
        "grep -ho '\"label\":\"[^\"]*\"' ~/.claude/projects/-x/s/subagents/workflows/wf_1/agent-a.meta.json",
        "cat /Users/me/.claude/projects/-x/s/subagents/workflows/wf_1/agent-a.meta.json "
        "/Users/me/.claude/projects/-x/s/subagents/workflows/wf_1/agent-b.meta.json",
        "jq .label ~/.claude/projects/-x/s/workflows/scripts/run.js",
    ],
)
def test_bash_read_of_non_transcript_file_under_projects_is_allowed(command: str) -> None:
    """Workflow ``*.meta.json`` and scripts sit under projects/ but are not transcripts (retro 156c7d9e)."""
    assert deny.names_transcript("Bash", {"command": command}) is None
    assert deny.decide(_payload("Bash", {"command": command})) == 0


def test_attached_redirect_does_not_hide_a_transcript_read() -> None:
    command = "cat ~/.claude/projects/-x/s.jsonl>/tmp/out.txt"
    assert deny.names_transcript("Bash", {"command": command}) == command


def test_grep_tool_on_non_transcript_file_under_projects_is_allowed() -> None:
    path = "/Users/me/.claude/projects/-x/s/subagents/workflows/wf_1/agent-a.meta.json"
    assert deny.names_transcript("Grep", {"path": path, "pattern": "label"}) is None
