# claude-mem README (thedotmack/claude-mem)

- Citation: thedotmack, claude-mem repository README
- URL: https://github.com/thedotmack/claude-mem
- Accessed: 2026-12-10
- Perspective: practitioner

## Verbatim quotes

- "Hooks in your agent hand each tool call (what it reads, edits and runs) to a small local worker."
- "A second agent turns that activity into short observations, and writes a summary when the session ends."
- "searches your project history in three steps (index, timeline, details)"
- "Get compact index with IDs (~50-100 tokens/result)"
- "Fetch full details ONLY for filtered IDs (~500-1,000 tokens/result)"
- "Index rows are about a tenth the size of a full record"
- "The ratio is not a measured recall or end-to-end saving"
- "SQLite at `~/.claude-mem/claude-mem.db` holds sessions, observations and summaries."
- "a local HTTP service managed by Bun."

## Relevance

The most popular Claude Code memory plugin implements automatic (hook-driven, not volunteered) capture, LLM-written per-session summaries, and a three-level progressive-disclosure retrieval with IDs as lightweight identifiers. It is the closest existing reference design. Its maintainers explicitly say the 10x index-to-detail ratio is not a measured recall saving. Moving parts: a Bun HTTP worker, a second agent, SQLite plus Chroma. See card 16 for an independent test of its capture reliability and per-request token overhead.
