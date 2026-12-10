# Source Card: cass / coding_agent_session_search (Dicklesworthstone)

**Citation:** Dicklesworthstone. "coding_agent_session_search" (cass). GitHub repository, Rust. ~1.3k stars, 40 open issues, 7,904 commits at access; crates.io newest 0.7.0 per README.

**URL:** https://github.com/Dicklesworthstone/coding_agent_session_search ; README https://raw.githubusercontent.com/Dicklesworthstone/coding_agent_session_search/main/README.md

**Date accessed:** 2026-12-10

**Perspective category:** Practitioner

**Quote fidelity:** extracted by WebFetch summarizer from the first 100k of a 297k-character README; verify

## Verbatim quotes

1. "Ingests history from 35 local agent connectors" (README)
2. "SQLite is the source of truth for indexed conversations and messages." (README)
3. "using Reciprocal Rank Fusion (RRF) when semantic assets are ready" (README, hybrid search)
4. "Always use `--robot` or `--json`." (README, agent usage guidance)
5. "`--timeout` is in milliseconds, while `--max-tokens` limits approximate output size." (README)
6. "Missing, stale, or incompatible lexical assets are treated as derived-state problems" (README)
7. "the sub-60ms figure is the engine query" and a one-shot robot search "currently spends roughly a second in archive open and integrity preflight on a ~10 GB archive" (README, latency)

## Relevance note

The most agent-oriented design found: a single CLI binary (no MCP server required) with "robot" JSON output, an output token budget flag, field selection (`--fields minimal` returns only path/line/agent/ids), stdout-data/stderr-diagnostics separation, lexical BM25 with prefix matching plus optional hash or model embeddings fused by RRF, and an explicit stance that the index is derived state that can be rebuilt. It ingests many agents' formats (Claude Code, Codex, Cursor, Aider, Gemini CLI, etc.), which is also its maintenance surface. Reported scale: ~1 s per one-shot query on a 10 GB archive. No recall or usefulness measurement found. Very high commit count with low stars suggests a fast-moving single-maintainer project.
