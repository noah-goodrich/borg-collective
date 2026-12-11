# episodic-memory README (obra/episodic-memory)

- Citation: Jesse Vincent (obra), episodic-memory repository README
- URL: https://github.com/obra/episodic-memory
- Accessed: 2026-12-10
- Perspective: practitioner

## Verbatim quotes

- "Copies new conversations from `~/.claude/projects`, `~/.claude/transcripts`,"
- "Extracts user-agent exchanges from Claude Code JSONL, Codex rollout JSONL, or opencode transcript JSONL"
- "Override model (default: haiku)"
- "Indexes conversations at the end of each session."
- "Summaries are display-only: they decorate search results and are never embedded or searched"
- "Disable the summarization pass entirely (search is unaffected)"
- "Stores in SQLite with sqlite-vec for fast similarity search"
- "Generates vector embeddings using Transformers.js (local, offline)"
- "A `text` search only matches an exchange when the entire query appears verbatim and contiguous in one message"
- Exclusion marker: "Conversations containing this marker anywhere in their content will be archived but not indexed:"

## Relevance

A practitioner design that deliberately keeps the raw exchange as the searchable unit and demotes the Haiku per-conversation summary to display-only decoration, so a bad summary cannot hide a needle. It also archives (copies) transcripts out of ~/.claude/projects, which protects against Claude Code's retention sweep. Exchange-level (user+assistant pair) chunking is the "value granularity" choice LongMemEval found mattered. Embeddings are local; single-file SQLite, no server.
