"""Tests for borg_core.evals.history: the append, the Wilson interval, the per-SHA trend and the report CLI."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from borg_core.evals import history, runstats

REPO = Path(__file__).resolve().parents[2]
RECORDED = REPO / "evals" / "cortex-agents" / "recorded"


def _rec(case: str, verdict: str, sha: str = "aaaaaaa1", ts: str = "2026-11-01T00:00:00Z", harness: str = "h") -> dict:
    return {"ts": ts, "harness": harness, "case": case, "git_sha": sha, "verdict": verdict, "reason": ""}


def _write(path: Path, records: list[dict]) -> None:
    for rec in records:
        history.append(rec, path)


def test_empty_or_missing_file_reports_nothing_and_exits_zero(tmp_path, capsys):
    assert history.main(["--report", "--path", str(tmp_path / "absent.jsonl")]) == 0
    (tmp_path / "empty.jsonl").write_text("")
    assert history.main(["--report", "--path", str(tmp_path / "empty.jsonl")]) == 0
    captured = capsys.readouterr()
    assert captured.out == "" and captured.err == ""


def test_mixed_verdicts_and_skip_error_counted_but_not_in_the_rate(tmp_path, capsys):
    path = tmp_path / "h.jsonl"
    verdicts = ["pass", "pass", "pass", "fail", "skip", "error", "skip"]
    _write(path, [_rec("P1", v, ts=f"2026-11-01T00:00:0{i}Z") for i, v in enumerate(verdicts)])
    assert history.main(["--report", "--path", str(path)]) == 0
    first = capsys.readouterr().out.splitlines()[0]
    assert "h/P1" in first and "n=4 pass=3 skip=2 error=1" in first
    low, high = runstats.wilson(3, 4)
    assert f"[{low:.3f}, {high:.3f}]" in first


def test_a_case_with_only_skips_is_shown_with_no_interval(tmp_path, capsys):
    path = tmp_path / "h.jsonl"
    _write(path, [_rec("P1", "skip")])
    history.main(["--report", "--path", str(path)])
    assert "n=0 pass=0 skip=1 error=0  wilson95=n/a" in capsys.readouterr().out


def test_per_sha_trend_is_in_time_order_not_file_order(tmp_path, capsys):
    path = tmp_path / "h.jsonl"
    _write(
        path,
        [
            _rec("P1", "pass", sha="bbbbbbb2", ts="2026-11-02T00:00:00Z"),
            _rec("P1", "fail", sha="aaaaaaa1", ts="2026-11-01T00:00:00Z"),
            _rec("P1", "pass", sha="aaaaaaa1", ts="2026-11-01T01:00:00Z"),
            _rec("P1", "pass", sha="bbbbbbb2", ts="2026-11-02T01:00:00Z"),
        ],
    )
    history.main(["--report", "--path", str(path)])
    trend = [ln for ln in capsys.readouterr().out.splitlines() if ln.startswith("trend")]
    assert trend == ["trend h/P1  aaaaaaa:1/2 bbbbbbb:2/2"]


def test_a_malformed_line_is_skipped_and_counted_on_stderr(tmp_path, capsys):
    path = tmp_path / "h.jsonl"
    _write(path, [_rec("P1", "pass")])
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(
            "not json\n[1,2]\n" + json.dumps({"harness": "h", "case": "x", "ts": "t", "verdict": "bogus"}) + "\n"
        )
    assert history.main(["--report", "--path", str(path)]) == 0
    captured = capsys.readouterr()
    assert "h/P1  n=1 pass=1" in captured.out
    assert "skipped 3 malformed line(s)" in captured.err


def test_append_writes_one_line_and_rejects_a_bad_verdict(tmp_path):
    path = tmp_path / "deep" / "dir" / "h.jsonl"
    history.append(_rec("P1", "pass"), path)
    history.append(_rec("P2", "fail"), path)
    assert len(path.read_text().splitlines()) == 2
    with pytest.raises(ValueError):
        history.append(_rec("P3", "maybe"), path)


def test_env_override_names_the_store(tmp_path, monkeypatch):
    monkeypatch.setenv("BORG_EVAL_HISTORY", str(tmp_path / "x.jsonl"))
    assert history.history_path() == tmp_path / "x.jsonl"
    monkeypatch.delenv("BORG_EVAL_HISTORY")
    monkeypatch.setenv("XDG_STATE_HOME", str(tmp_path / "state"))
    assert history.history_path() == tmp_path / "state" / "borg" / "evals" / "history.jsonl"


def test_cli_record_derives_from_the_result_file_and_stamps_the_sha(tmp_path):
    store = tmp_path / "h.jsonl"
    code = history.main(
        [
            "--record",
            "--harness",
            "cortex-agents",
            "--case",
            "assume",
            "--verdict",
            "pass",
            "--result",
            str(RECORDED / "stream-alias.jsonl"),
            "--sha",
            "deadbeefcafe",
            "--path",
            str(store),
        ]
    )
    assert code == 0
    rec = json.loads(store.read_text())
    assert (rec["harness"], rec["case"], rec["verdict"], rec["git_sha"]) == (
        "cortex-agents",
        "assume",
        "pass",
        "deadbeefcafe",
    )
    assert (rec["turns"], rec["input_tokens"], rec["output_tokens"]) == (2, 6, 167)
    assert rec["model"] == "claude-sonnet-5-5"


def test_record_without_a_result_still_records_a_skip_with_its_reason(tmp_path):
    store = tmp_path / "h.jsonl"
    history.main(
        [
            "--record",
            "--harness",
            "h",
            "--case",
            "P1",
            "--verdict",
            "skip",
            "--reason",
            "claude unavailable",
            "--sha",
            "abc",
            "--path",
            str(store),
        ]
    )
    rec = json.loads(store.read_text())
    assert rec["verdict"] == "skip" and rec["reason"] == "claude unavailable" and rec["cost_usd"] is None


def test_record_requires_harness_case_and_verdict(tmp_path):
    assert history.main(["--record", "--harness", "h", "--path", str(tmp_path / "h.jsonl")]) == 2


def test_record_with_plugin_eval_result_stores_its_cost_and_a_bad_file_stores_null(tmp_path):
    good = tmp_path / "agg.json"
    good.write_text(json.dumps({"schemaVersion": 1, "costUsd": 0.31}))
    bad = tmp_path / "bad.json"
    bad.write_text("{nope")
    path = tmp_path / "h.jsonl"
    base = ["--record", "--harness", "link-next", "--case", "c", "--verdict", "pass", "--sha", "s", "--path", str(path)]
    assert history.main([*base, "--plugin-eval-result", str(good)]) == 0
    assert history.main([*base, "--plugin-eval-result", str(bad)]) == 0
    assert history.main([*base, "--plugin-eval-result", str(tmp_path / "missing.json")]) == 0
    assert [r["cost_usd"] for r in history.read_records(path)[0]] == [0.31, None, None]


def _record_args(store, verdict, *extra, harness="h"):
    base = ["--record", "--harness", harness, "--case", "P1", "--verdict", verdict, "--sha", "abc"]
    return [*base, "--path", str(store), *extra]


def _fake_claude(path: Path, version: str) -> str:
    path.write_text(f"#!/bin/sh\necho '{version} (Claude Code)'\n")
    path.chmod(0o755)
    return str(path)


def _stream_with_version(path: Path, version: str) -> str:
    path.write_text(json.dumps({"type": "system", "subtype": "init", "claude_code_version": version}) + "\n")
    return str(path)


def _version_of(store: Path):
    return json.loads(store.read_text())["cli_version"]


def test_record_asks_exactly_the_binary_the_harness_names(tmp_path):
    store = tmp_path / "h.jsonl"
    history.main(_record_args(store, "pass", "--claude-bin", _fake_claude(tmp_path / "claude-a", "1.1.1")))
    assert _version_of(store) == "1.1.1"


def test_record_prefers_the_version_the_run_reported_over_the_binary(tmp_path):
    store = tmp_path / "h.jsonl"
    stream = _stream_with_version(tmp_path / "s.jsonl", "2.1.300")
    claude = _fake_claude(tmp_path / "claude-a", "9.9.9")
    history.main(_record_args(store, "pass", "--result", stream, "--claude-bin", claude))
    assert _version_of(store) == "2.1.300"


def test_an_error_recorded_after_launch_keeps_the_version(tmp_path):
    store = tmp_path / "h.jsonl"
    claude = _fake_claude(tmp_path / "claude-a", "3.3.3")
    history.main(_record_args(store, "error", "--reason", "runner interrupted (exit 130)", "--claude-bin", claude))
    assert _version_of(store) == "3.3.3"


@pytest.mark.parametrize("verdict", ["error", "skip", "pass", "fail"])
def test_a_record_without_the_flag_gets_no_version_whatever_the_verdict(tmp_path, monkeypatch, verdict):
    monkeypatch.setenv("BORG_CLAUDE_BIN", _fake_claude(tmp_path / "claude-env", "2.1.326"))
    monkeypatch.setenv("PATH", f"{tmp_path}:/usr/bin:/bin")
    _fake_claude(tmp_path / "claude", "2.1.326")
    store = tmp_path / "h.jsonl"
    history.main(_record_args(store, verdict, "--reason", "claude CLI not found on PATH"))
    assert _version_of(store) is None


def test_a_skip_without_the_flag_never_runs_a_binary(tmp_path, monkeypatch):
    def boom(_binary):
        raise AssertionError("no flag, no binary asked")

    monkeypatch.setattr(history, "_cli_version", boom)
    store = tmp_path / "h.jsonl"
    history.main(_record_args(store, "skip", "--reason", "cap"))
    assert _version_of(store) is None


def test_a_cortex_record_drops_the_version_its_stream_carries(tmp_path):
    store = tmp_path / "h.jsonl"
    stream = _stream_with_version(tmp_path / "s.jsonl", "2.1.326")
    history.main(_record_args(store, "pass", "--result", stream, harness="cortex-agents"))
    assert _version_of(store) is None


def test_the_flag_wins_over_BORG_CLAUDE_BIN(tmp_path, monkeypatch):  # pylint: disable=invalid-name
    monkeypatch.setenv("BORG_CLAUDE_BIN", _fake_claude(tmp_path / "claude-b", "2.2.2"))
    store = tmp_path / "h.jsonl"
    history.main(_record_args(store, "pass", "--claude-bin", _fake_claude(tmp_path / "claude-a", "1.1.1")))
    assert _version_of(store) == "1.1.1"


def test_a_relative_or_non_executable_flag_gives_null_and_never_falls_back(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("BORG_CLAUDE_BIN", _fake_claude(tmp_path / "claude-env", "2.2.2"))
    monkeypatch.setenv("PATH", f"{tmp_path}:/usr/bin:/bin")
    _fake_claude(tmp_path / "claude", "2.2.2")
    plain = tmp_path / "plain"
    plain.write_text("#!/bin/sh\necho 4.4.4\n")
    plain.chmod(0o644)
    for bad in ("claude-env", "./claude-env", "claude", str(plain), str(tmp_path / "missing"), str(tmp_path)):
        store = tmp_path / f"{abs(hash(bad))}.jsonl"
        history.main(_record_args(store, "pass", "--claude-bin", bad))
        assert _version_of(store) is None, bad


def test_the_launch_time_version_is_recorded_without_asking_any_binary(tmp_path, monkeypatch):
    def boom(_binary):
        raise AssertionError("the version was read at launch; nothing is asked at record time")

    monkeypatch.setattr(history, "_cli_version", boom)
    store = tmp_path / "h.jsonl"
    history.main(_record_args(store, "error", "--reason", "runner interrupted (exit 130)", "--cli-version", "6.6.6"))
    assert _version_of(store) == "6.6.6"


def test_the_launch_time_version_beats_the_binary_as_it_is_now(tmp_path):
    store = tmp_path / "h.jsonl"
    updated = _fake_claude(tmp_path / "claude-a", "7.7.7")
    history.main(_record_args(store, "pass", "--cli-version", "6.6.6", "--claude-bin", updated))
    assert _version_of(store) == "6.6.6"


def test_the_version_the_stream_observed_wins_over_the_launch_time_one(tmp_path):
    store = tmp_path / "h.jsonl"
    stream = _stream_with_version(tmp_path / "s.jsonl", "2.1.300")
    history.main(_record_args(store, "pass", "--result", stream, "--cli-version", "6.6.6"))
    assert _version_of(store) == "2.1.300"


def test_a_launch_that_read_no_version_with_a_silent_stream_records_null(tmp_path):
    store = tmp_path / "h.jsonl"
    history.main(_record_args(store, "error", "--reason", "r", "--cli-version", ""))
    assert _version_of(store) is None


def test_a_rerecord_keeps_the_version_its_stored_stream_observed(tmp_path):
    store = tmp_path / "h.jsonl"
    stream = _stream_with_version(tmp_path / "s.jsonl", "2.1.300")
    history.main(_record_args(store, "pass", "--result", stream, "--cli-version", "2.1.300"))
    assert _version_of(store) == "2.1.300"
