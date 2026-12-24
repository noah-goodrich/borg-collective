# PreToolUse guard timings and fail-open status (2026-12-03)

Source: the "Time the guards" item in research PR #586. Goal: every PreToolUse guard the plugin registers finishes far inside its timeout, so the timeout never decides anything, and an error inside a guard allows the call.

## Method

- Machine: Apple Silicon, macOS 27.2, `/bin/bash` 3.2.57, jq 1.7.1.
- Harness: `scripts/time-pretooluse-guards.py --runs 30 --markdown`. Each run starts a fresh process, the way Claude Code does. Two warm-up runs per row are discarded; 30 runs are kept.
- Payloads: a typical Bash call (a `git status | grep | head` pipeline) and a `git commit`, an Agent call (scout, haiku), a Workflow call (inline script with one scout `agent()`), an Edit. The three agent-scoped guards (verifier, scout, nanoprobe) exit in about 4 ms for every other caller, so they are timed both ways: as a stranger and as their own agent type.
- The dispatch guard is timed armed (`BORG_USAGE_HALT_ENABLED=1`), its slower path. The resume ledger writes go to a temp dir.
- Figures swing with load and hardware (hooks/CLAUDE.md measured about 35% between runs). Treat them as an order of magnitude, not a contract. Timing is evidence here, not a CI gate.

## Timings (ms)

| Guard | Payload | Timeout s | p50 | p95 | max |
|-------|---------|-----------|-----|-----|-----|
| bash-guard | Bash | 5 | 90 | 96 | 98 |
| bash-guard | Bash commit | 5 | 78 | 81 | 83 |
| pre-commit-remind | Bash | 10 | 16 | 17 | 18 |
| pre-commit-remind | commit | 10 | 27 | 29 | 36 |
| plan-promote | Edit | 10 | 62 | 64 | 65 |
| dispatch-guard | Agent | 5 | 34 | 36 | 36 |
| dispatch-guard | Workflow | 5 | 34 | 35 | 36 |
| workflow-model-guard | Workflow | 5 | 49 | 50 | 52 |
| agent-model-guard | Agent | 5 | 37 | 38 | 39 |
| supabase-guard | Bash | 5 | 33 | 34 | 34 |
| verifier-guard | Bash | 5 | 4 | 4 | 5 |
| verifier-guard | as verifier | 5 | 44 | 45 | 45 |
| scout-readonly-guard | Bash | 5 | 4 | 4 | 5 |
| scout-readonly-guard | as scout | 5 | 36 | 37 | 37 |
| nanoprobe-guard | Bash | 5 | 4 | 4 | 4 |
| nanoprobe-guard | as nanoprobe | 5 | 32 | 33 | 34 |
| resume-hook | Agent | 5 | 30 | 31 | 36 |
| resume-hook | Workflow | 5 | 29 | 30 | 30 |

- The slowest p95 is `bash-guard` at 96 ms, 1.9% of its 5 s timeout. The 20% line is 1 s (5 s timeouts) or 2 s (10 s timeouts), so no guard needs a speed fix.
- All 18 rows allowed the call (exit 0) with these payloads. A Workflow with a bare `name` is denied by design (saved workflow not found), which the harness avoids by passing an inline script.
- `bash-guard` is the heaviest because it forks roughly two dozen helper processes per call; hooks/CLAUDE.md already records that and the port-on-next-change rule.

## Fail-open status

An error inside a guard (garbage or empty stdin, no jq, no python3, missing state, unreadable cwd) must exit 0. Policy denials (exit 2) are a different thing and stay.

| Guard | Header says | Observed |
|-------|-------------|----------|
| bash-guard | silent | open |
| pre-commit-remind | always exit 0 | open |
| plan-promote | always exit 0 | open |
| dispatch-guard | fail OPEN | open |
| workflow-model-guard | fail OPEN | open |
| agent-model-guard | fail OPEN | open |
| supabase-guard | fail-open | was closed |
| verifier-guard | silent | open |
| scout-readonly-guard | silent | open |
| nanoprobe-guard | fail OPEN | open |
| resume-hook | always exit 0 | open |

- `supabase-guard` exited 5 on garbage or non-object stdin: under `set -euo pipefail`, a failed `jq` inside `COMMAND=$(...)` aborted the script. Fixed with `|| exit 0` (command) and `|| CWD=""` (cwd). Exit 5 is not a block in Claude Code, but it surfaced a hook error on a call the header promises to ignore.
- `bash-guard`, `verifier-guard` and `scout-readonly-guard` headers do not say fail-open. They all exit 0 on every internal error probed, so there is nothing to flip and no policy call is pending. Their behavior is not pinned by tests, because the header makes no promise.
- Pinned by `tests/pretooluse_failopen.bats` (16 tests) for every guard whose header promises it. The only time bound in the tests is a 10 s `timeout` so a hang cannot pass as an allow.

## Decision 2026-12-23: no `"onFailure": "block"` on the guards

Claude Code 2.1.329 made a PreToolUse hook that errors stop refusing a Code Mode script's tool call, matching its behavior outside Code Mode, and offers `"onFailure": "block"` on a command, HTTP or MCP tool hook that must refuse. Borg keeps the contract above: an internal error exits 0 and only a deliberate policy denial exits 2. Every guard already exits 0 on every internal error, so the new default changes nothing, and `onFailure: "block"` would add one failure mode: a guard that times out (5 s) or cannot start would block every Bash, Write or Agent call on a loaded or half-installed machine. Revisit only if a guard is made to fail closed on purpose; then set the key on that hook alone in `scripts/build-plugin.sh` and extend `tests/pretooluse_failopen.bats`.
