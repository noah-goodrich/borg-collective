# Source Card: claude-mem (thedotmack) README and issue tracker

**Citation:** thedotmack. "claude-mem." GitHub repository, Apache-2.0. Version badge 17.3.3; ~122.5k stars, 53 open issues, 5,482 commits on main at access time.

**URL:** https://github.com/thedotmack/claude-mem ; issues search https://github.com/thedotmack/claude-mem/issues?q=is%3Aissue+tokens+OR+context+OR+stale+OR+privacy ; issue #1464 https://github.com/thedotmack/claude-mem/issues/1464

**Date accessed:** 2026-12-10

**Perspective category:** Practitioner (README) and Boots-on-the-ground (issues)

**Quote fidelity:** extracted by WebFetch summarizer; verify. Star count read from the repo page as rendered; unusually high, verify independently.

## Verbatim quotes

1. "Hooks in your agent hand each tool call (what it reads, edits and runs) to a small local worker." (README)
2. "A second agent turns that activity into short observations, and writes a summary when the session ends." (README)
3. "SQLite at `~/.claude-mem/claude-mem.db` holds sessions, observations and summaries." (README)
4. "Chroma adds semantic search on top of SQLite's keyword search." (README)
5. "Each session opens with a compact index of past observations." (README)
6. "The ratio is not a measured recall or end-to-end saving." (README, caveat on its index-vs-full-record token ratio)
7. Issue #6947: "15.3.0 hooks + 16.0.2 worker: spooled observations are discarded at DEBUG, capture stops with no visible error" (closed)
8. Issue #6992: "[Bug] Work View / Owner Goals background agent retries exhaust Claude Code subscription limits while idle" (closed)
9. Issue #7019: "Per-prompt semantic injection blocks the worker event loop for a time that grows with prompt length (17.2.0+)…" (closed; title truncated by extractor)
10. Issue #6758: "Typed search still drops Chroma matches older than 90 days, so recent rows push old keyword matches off the page" (closed)

## Relevance note

The most-adopted Claude Code memory project. Architecture: every-tool-call capture via hooks into a long-running local worker (port 37777 per third-party docs), a second LLM ("observer") that writes observations and end-of-session summaries, SQLite with FTS5 plus Chroma vectors, auto-injected compact index at SessionStart, and MCP tools (`search`, `timeline`, `get_observations`) driven by a skill for progressive disclosure. It gets the retrieval interface right (index first, detail on demand) but carries many moving parts: a daemon, a vector store, an LLM-in-the-loop capture path with its own cost, and cloud sync. The issue tracker shows the classic failure modes: capture silently stopping, background LLM work burning subscription quota while idle, injection latency growing with prompt length, and ranking bias against older items. Issue #1464 (per search snippet) asks to skip SessionStart injection inside subagents, i.e., injection noise. Self-described savings are explicitly unmeasured.
