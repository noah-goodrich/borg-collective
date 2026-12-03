#!/usr/bin/env python3
"""Time every PreToolUse guard the plugin registers, over N runs each, with representative stdin payloads.

Usage: scripts/time-pretooluse-guards.py [--runs 25] [--markdown]

Prints p50 / p95 / max wall time per (guard, payload) in milliseconds next to the registered timeout. Each run is a
fresh process, as Claude Code starts it. State the guards write (the resume ledger) goes to a temp dir. Timing is an
evidence tool, not a CI gate: figures swing with load and hardware.
"""

import argparse
import json
import os
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOOKS = os.path.join(ROOT, "hooks")

BASH = {"tool_name": "Bash", "tool_input": {"command": "git status --short | grep -v foo | head -20"}}
BASH_COMMIT = {"tool_name": "Bash", "tool_input": {"command": 'git commit -m "feat: x"'}}
AGENT = {
    "tool_name": "Agent",
    "tool_input": {"subagent_type": "borg-collective:borg-scout", "model": "haiku", "prompt": "find the thing"},
}
WORKFLOW = {
    "tool_name": "Workflow",
    "tool_input": {
        "script": "const r = await agent('scan', {agentType: 'borg-collective:borg-scout'}); return r",
    },
}


def _as(agent_type, base=None):
    return dict(base or BASH, agent_type=agent_type)


EDIT = {"tool_name": "Edit", "tool_input": {"file_path": os.path.join(ROOT, "README.md")}}

# (script, registered timeout seconds, matcher, [(payload label, payload, extra args)])
GUARDS = [
    ("bash-guard.sh", 5, "Bash", [("Bash", BASH, []), ("Bash commit", BASH_COMMIT, [])]),
    ("pre-commit-remind.sh", 10, "Bash", [("Bash", BASH, []), ("Bash commit", BASH_COMMIT, [])]),
    ("borg-plan-promote.sh", 10, "Edit|Write|NotebookEdit", [("Edit", EDIT, [])]),
    ("borg-dispatch-guard.sh", 5, "Agent|Workflow", [("Agent", AGENT, []), ("Workflow", WORKFLOW, [])]),
    ("borg-workflow-model-guard.sh", 5, "Workflow", [("Workflow", WORKFLOW, [])]),
    ("borg-agent-model-guard.sh", 5, "Agent|Task", [("Agent", AGENT, [])]),
    ("borg-supabase-guard.sh", 5, "Bash", [("Bash", BASH, [])]),
    (
        "borg-verifier-guard.sh",
        5,
        "Bash",
        [("Bash", BASH, []), ("Bash as verifier", _as("borg-collective:borg-verifier"), [])],
    ),
    (
        "scout-readonly-guard.sh",
        5,
        "Bash",
        [("Bash", BASH, []), ("Bash as scout", _as("borg-collective:borg-scout"), [])],
    ),
    (
        "borg-nanoprobe-guard.sh",
        5,
        "Skill|Write|Edit|MultiEdit|NotebookEdit|Bash",
        [("Bash", BASH, []), ("Bash as nanoprobe", _as("borg-collective:borg-nanoprobe"), [])],
    ),
    (
        "borg-resume-hook.sh",
        5,
        "Agent|Workflow",
        [("Agent", AGENT, ["PreToolUse"]), ("Workflow", WORKFLOW, ["PreToolUse"])],
    ),
]


def pct(values, q):
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(round(q * (len(ordered) - 1))))]


def time_one(script, payload, extra, env, runs):
    data = json.dumps(dict(payload, cwd=ROOT, session_id="timing", hook_event_name="PreToolUse")).encode()
    cmd = ["/bin/bash", os.path.join(HOOKS, script)] + extra
    samples = []
    rc = set()
    for i in range(runs + 2):
        start = time.perf_counter()
        proc = subprocess.run(cmd, input=data, env=env, cwd=ROOT, capture_output=True)
        elapsed = (time.perf_counter() - start) * 1000
        if i >= 2:  # two warm-up runs are discarded
            samples.append(elapsed)
            rc.add(proc.returncode)
    return samples, sorted(rc)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=25)
    parser.add_argument("--markdown", action="store_true")
    args = parser.parse_args()
    if args.runs < 20:
        sys.exit("--runs must be at least 20")
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ, BORG_RESUME_DIR=os.path.join(tmp, "resume"))
        env["BORG_USAGE_HALT_ENABLED"] = "1"  # time the dispatch guard armed, its slower path
        env.pop("CLAUDE_PLUGIN_ROOT", None)
        rows = []
        for script, timeout, _matcher, cases in GUARDS:
            for label, payload, extra in cases:
                samples, rc = time_one(script, payload, extra, env, args.runs)
                rows.append((script, label, timeout, pct(samples, 0.5), pct(samples, 0.95), max(samples), rc))
    for script, label, timeout, p50, p95, mx, rc in rows:
        share = p95 / (timeout * 1000) * 100
        if args.markdown:
            print(f"| {script} | {label} | {timeout} | {p50:.0f} | {p95:.0f} | {mx:.0f} | {share:.1f}% | {rc} |")
        else:
            print(
                f"{script:32} {label:12} timeout={timeout}s p50={p50:6.0f} p95={p95:6.0f} max={mx:6.0f} ms "
                f"p95/timeout={share:4.1f}% rc={rc}"
            )
    print(f"# runs={args.runs} median-of-medians={statistics.median(r[3] for r in rows):.0f} ms", file=sys.stderr)


if __name__ == "__main__":
    main()
