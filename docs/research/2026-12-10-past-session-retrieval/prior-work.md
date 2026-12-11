Generated: 2026-12-10

# Prior Work (D1 catalog, quarantined)

Prior work catalogued and quarantined; the options in recommendation.md were generated from zero by the track findings.

Each entry: what it is · where it lives · what it gets right · what it gets wrong.

- **Brute force (status quo).** `rg`/`grep` plus whole-file Read, or an Explore / `borg-scout` subagent. Lives in the harness. Right: no moving parts, always fresh, exact matches. Wrong: misses paraphrases; one JSONL line can carry tens of KB of tool output, so a hit drags noise into context.
- **cairn (retired 2026-08).** Postgres + pgvector knowledge graph behind MCP. Lives in `~/dev/cairn`, research index `docs/research/README.md`. Right: derived capture from checkpoints built a 4,232-atom corpus. Wrong: cross-project semantic recall measured at the null baseline (0.4%); voluntary writes produced one real row in five months; a server to run.
- **borg checkpoints.** `<repo>/.borg/checkpoints/*.md`, written by `/borg-link-up` and the PreCompact hook, newest one injected at SessionStart. 673 files across 17 repositories. Right: same-project amnesia (16.7% restatement) is served; derived, not volunteered. Wrong: only the newest is read; the other 672 are reachable only by grep.
- **Claude Code auto-memory.** `~/.claude/projects/<slug>/memory/MEMORY.md` index plus one file per fact; reads logged by `hooks/borg-memory-read-log.sh` to `memory-hits.log`. Right: an always-loaded index with on-demand detail (progressive disclosure). Wrong: the agent volunteers every write; the index is per-project.
- **Handovers.** `~/.claude/handovers/latest.md` (592 KB directory), read on request after a compaction. Right: one known place. Wrong: long and often stale, per the global CLAUDE.md.
- **Claude Code transcripts.** `~/.claude/projects/<slug>/*.jsonl`, about 2.0 GB, 1,644 files. Right: complete raw record, written for free. Wrong: `cleanupPeriodDays` is unset in `~/.claude/settings.json` (flagged in checkpoint 2026-08-25-1738, still unset on 2026-12-10), so Claude Code keeps roughly a 30-day rolling window; only 58 of 1,644 files are older than 31 days.
- **borg transcript readers.** `borg_core/spend/parse.py` (token spend), `borg nanoprobe-log`, `borg scan`, `borg recon` adapters. Right: JSONL parsing already exists and is tested. Wrong: none of them answers a content question.
- **Curated decision logs.** `docs/agents/learned.md`, `docs/plans/assimilated/`, `docs/research/`. The project CLAUDE.md says to grep these before assuming something is undocumented. Right: high signal per byte. Wrong: reached only by grep.
- **Prompt history.** `~/.claude/history.jsonl`. Right: every typed prompt across projects. Wrong: prompts only, no answers.
- **Prior research.** cairn `docs/research/` (anti-KG evidence, KG steel-man, post-cairn strategy), `docs/research/2026-09-03-*` (token efficiency, context rot), `docs/research/2026-12-03-claude-native-vs-bespoke/` (standing rule: native seams with a canary).
