# Borg Orchestration Architecture (frozen spec)

Generated: 2026-07-07 · Status: STABLE — freeze these decisions so lighter models (Opus 4.8 / Sonnet) run the
harness without re-deriving the multi-agent philosophy. Routing lives in `docs/agent-routing.md`; this doc is the
other half — the handoff state-machine and the decisions that are settled. Grounded in the 2026-05-23 agent-teams
research (`docs/research/2026-05-23-agent-teams/analysis.md`, 16 source cards) and the current `agents/*.md`.

## The one-paragraph model

Borg is an **orchestrator-worker** system, NOT an inter-agent mesh. A single Queen (the human-driven Claude
session at `BORG_ORCHESTRATOR_ROOT`) briefs, spawns, monitors, and synthesizes; specialist subagents do the work
and report back to the Queen. Workers never talk to each other. This is the settled architecture — the
research, the AntStack 5-layer model, and the Cognition contrarian position all converge on it, and Anthropic's
experimental Agent Teams are deliberately NOT adopted at indie scale (token cost + experimental status).

## The Queen

There is no Queen *agent file* — the Queen is the main session whose CWD is exactly
`BORG_ORCHESTRATOR_ROOT` (default `~/dev`); `borg-hooks.sh` classifies the session by that CWD.

- **Owns:** morning briefing synthesis (registry.json + per-repository `.borg/checkpoints/`); priority scoring
  (`borg next`, one recommendation); work/life boundary speed-bumps; spawning + monitoring specialists;
  synthesizing lean return summaries.
- **Never does:** write `registry.json` (hook-excluded when CWD = root); **edit repository files** — it briefs,
  spawns, monitors, synthesizes. Code changes go through workers in their own worktrees.
- **Is the dominant cost center** (~96% of session spend, driven by cache reads of the growing context every
  turn). The primary cost lever is keeping the Queen context lean: delegate verbose reads to scouts, get
  distilled summaries back. (Framework-doc edits like this file are the narrow exception — they are the
  Queen's own artifacts, not repository code.)
  Running `/context` costs about 15k tokens in the transcript (one row per MCP tool, in two formats), so run it
  in a throwaway session, never in the Queen.

## The handoff state-machine

```
Queen receives a task
  │
  ├─ fully specified, no judgment?
  │     ├─ read-only search        → borg-scout      (Haiku/low,   ≤500 chars back)
  │     └─ mechanical change       → borg-grunt      (Haiku/low,   ≤300 chars back)
  │
  ├─ needs judgment, single concern?
  │     ├─ from-zero web research   → borg-researcher (Haiku/med,   writes to a file, ≤500 back)
  │     ├─ blind proposal review → borg-reviewer      (Sonnet/high, cold, ≤800 words); code diff → /code-review
  │     └─ implement / fix / test   → borg-nanoprobe  (Sonnet/med,  own worktree → PR, ≤500 back)
  │
  └─ genuinely open-ended, no writable brief (RARE)
        └─ claude / general-purpose (inherited session model — LAST RESORT, not a default)
```

Worker → Queen is the only edge. There is no worker → worker edge. A worker that needs another worker's
output returns to the Queen, which spawns the next.

## Frozen decisions (do not re-litigate without a new research pass)

1. **Orchestrator-worker only; no inter-agent messaging.** Workers report to the Queen; they never message
   each other. Agent Teams stay off.
2. **Cost-ordered routing with explicit model tiers.** scout/grunt → Haiku; researcher → Haiku/med; nanoprobe → Sonnet/med;
   reviewer → Sonnet/high. `general-purpose` and untyped spawns are denied: use an allowlisted agentType, or
   an explicit `model` + `effort`. Gate conditions are fully specified in `docs/agent-routing.md`.
3. **Session-model rule (post-2026-07-07).** Queen and drone sessions launch on Opus at `xhigh`; every
   subagent must sit below that tier (Sonnet or Haiku, effort at most `high`), except research-tools agent types.
   Inside a `Workflow` script, `agent()` calls use an allowlisted `agentType` or an explicit `model:` plus effort —
   an untyped call is denied, not inherited. See `docs/agent-routing.md` for detail.
4. **Nanoprobe worktree protocol.** Create a worktree at `~/.local/state/borg/worktrees/<repo>/<slug>` → work
   and commit inside it → push branch + open PR → remove the worktree. Never place worktrees inside `.borg/`.
   `borg reap-worktrees` auto-cleans stale ones.
5. **Bounded termination.** Every loop/fan-out declares an explicit ceiling (e.g. `MAX_RETRIES=3`) before
   starting and hard-stops with a failure summary at the ceiling. Open-ended loops are a protocol violation.
6. **Lean-context return contracts.** grunt ≤300 chars; scout ≤500; nanoprobe/researcher ≤500; reviewer ≤800
   words. Never return raw file contents, full command output, diffs, or facts the Queen already has.
7. **Queen identity by CWD.** CWD == `BORG_ORCHESTRATOR_ROOT` ⇒ Queen: never writes registry.json,
   never edits repository files. Any other CWD is a repository session.
8. **Container commands via `drone exec <repository> -- <cmd>`.** Registry-by-name resolution is CWD-independent;
   relying on CWD for container routing is a protocol violation.
9. **SubagentStop → `~/.config/borg/agents.jsonl`.** One JSONL line per completion (id, agent_type,
   transcript_path, summary, status, finished_at, cwd). The worker's final message IS the logged summary, so it
   must be meaningful.

## Open questions (NOT frozen — carry to a future decision)

- **No Queen agent file / no unattended handoff protocol.** The Queen is human-driven; overnight,
  past-session-limit multi-repository orchestration has no defined handoff. See `[[unattended-agent-execution]]`.
- **Two divergent nanoprobe definitions.** The plugin copy (`claude-plugins/borg-collective/agents/`) has the
  scope gate + 5-read-before-write bound + `CLAUDE_CODE_MAX_OUTPUT_TOKENS:8000`; the main-repo copy lacks them,
  yet `borg setup` installs the main-repo copy to `~/.claude/agents/`. Reconcile: make the source-of-truth copy
  the one `borg setup` installs. See `[[borg-collective-source-of-truth]]`.
- **`borg-verify` skill** is in the skills table in docs/agents/files.md but missing from `docs/architecture.md`; its place in
  the shipping pipeline vs `/borg-assimilate` is undocumented.
- **Procedural-memory gap.** Skills (semantic) don't capture "how Noah does things across sessions" — no
  episodic layer replaced cairn after its 2026-08-08 decommission. Recommended-but-unadopted: an
  OpenMemory-style MCP.
- **Research-framework mapping.** The agent-teams research is GTM-scoped (4-tier delegation Tier 0–3); its
  transfer to the dev-orchestration tiers is implied but never formally mapped. `docs/agent-routing.md` is the operational
  implementation; it does not cite the research framework.
