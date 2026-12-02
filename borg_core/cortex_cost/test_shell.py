"""Test shell adapters with invented homes and commands, never real Cortex."""

import os
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def test_borg_dispatch(tmp_path):
    environment = dict(
        os.environ, HOME=str(tmp_path), XDG_CONFIG_HOME=str(tmp_path / "config"), XDG_STATE_HOME=str(tmp_path / "state")
    )
    result = subprocess.run(
        ["zsh", str(ROOT / "borg.zsh"), "cortex", "--help"],
        env=environment,
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 0, result.stderr
    assert "policy" in result.stdout
    assert "wake-check" in result.stdout


def test_wake_hook_holds_without_tmux_call(tmp_path):
    source = (ROOT / "bin/borg-cortex-watch").read_text()
    function = source[source.index("_fire_wake() {") : source.index("# Sweep due/orphaned entries:")]
    state = tmp_path / "state"
    (state / "cortex-cost").mkdir(parents=True)
    (state / "cortex-cost/installation.json").write_text("{}")
    script = "log() { :; }; borg() { return 1; }; tmux() { return 99; };\n" + function + "\n_fire_wake %1 repo now"
    result = subprocess.run(
        ["zsh", "-c", script],
        env=dict(os.environ, HOME=str(tmp_path), STATE_ROOT=str(state)),
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 1


def test_drone_quotes_directory_and_uses_policy(tmp_path):
    source = (ROOT / "drone.zsh").read_text()
    function = source[source.index("cmd_cortex() {") : source.index("# ── drone feature")]
    state = tmp_path / "state"
    (state / "borg/cortex-cost").mkdir(parents=True)
    (state / "borg/cortex-cost/installation.json").write_text("{}")
    prelude = """
_drone_resolve() { _proj_name=demo; _proj_dir="/invented/path with spaces"; }
dbg() { :; }; info() { :; }; die() { return 99; }
_drone_window_name() { print demo; }; _drone_find_window() { print demo; }
get_left_pane() { print %1; }; attach_or_switch() { :; }
_drone_apply_window_color() { :; }; _drone_repository_color() { :; }
borg() { return 1; }
tmux() { [[ "$1" == send-keys ]] && print -r -- "$4"; return 0; }
"""
    result = subprocess.run(
        ["zsh", "-c", prelude + function + "\ncmd_cortex demo"],
        env=dict(os.environ, HOME=str(tmp_path), XDG_STATE_HOME=str(state)),
        capture_output=True,
        text=True,
        check=False,
    )
    assert result.returncode == 0, result.stderr
    assert "borg cortex run --cwd /invented/path\\ with\\ spaces" in result.stdout
