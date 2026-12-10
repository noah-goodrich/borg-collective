# Source Record: obra/episodic-memory README

- **Full citation:** Vincent, Jesse (obra). "episodic-memory" GitHub README (Claude Code plugin). Read 2026-12-10.
- **URL:** https://github.com/obra/episodic-memory
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation
- **Perspective:** practitioner
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Semantic search for Claude Code, Codex, Cursor, opencode, and Oh My Pi (OMP) conversations."
2. "Copies new conversations from `~/.claude/projects`, `~/.claude/transcripts`... to archive and indexes them."
3. "Extracts user-agent exchanges from Claude Code JSONL."
4. "Stores in SQLite with sqlite-vec for fast similarity search."
5. "Generates vector embeddings using Transformers.js (local, offline)."
6. "the whole query is matched as a single case-insensitive substring." (text mode)
7. "Summaries are display-only: they decorate search results and are never embedded or searched."
8. "Indexes conversations at the end of each session."

Facts: MCP tools `search` (query, mode, limit, after, before, include_sidechains) and `read` (path, renders a conversation as markdown); summarization uses Haiku with up to 10 calls per sync; 32 open issues at read time.

## Key finding

The most direct prior art for this exact problem on Claude Code: it normalizes JSONL to user/agent exchanges, embeds locally, stores in SQLite plus sqlite-vec, syncs at session end, and exposes search plus a "read the conversation as markdown" tool over MCP. Notable departures from the constraints: it keeps its own archive copy of transcripts (a second source of truth) and its text mode is a substring match, not BM25. Its `read` tool is a useful pattern: search returns pointers, a second call fetches a rendered, bounded view.

Access status: live
