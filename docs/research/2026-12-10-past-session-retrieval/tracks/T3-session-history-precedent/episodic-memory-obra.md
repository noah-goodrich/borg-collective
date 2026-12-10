# Source Card: episodic-memory (obra / Jesse Vincent): README, launch post, issue tracker

**Citation:** (a) obra. "episodic-memory." GitHub repository (~514 stars, 32 open issues, 166 commits at access). (b) Vincent, Jesse. "Fixing Claude Code's amnesia." blog.fsck.com, 2025-10-23. (c) episodic-memory issue tracker.

**URL:** (a) https://github.com/obra/episodic-memory (b) https://blog.fsck.com/2025/10/23/episodic-memory (c) https://github.com/obra/episodic-memory/issues

**Date accessed:** 2026-12-10

**Perspective category:** Practitioner (a, b) and Boots-on-the-ground (c)

**Quote fidelity:** extracted by WebFetch summarizer; verify

## Verbatim quotes

1. "Copies new conversations from `~/.claude/projects`" (a, sync description)
2. "Stores in SQLite with sqlite-vec for fast similarity search" (a)
3. "Generates vector embeddings using Transformers.js (local, offline)" (a)
4. "Summaries are display-only: they decorate search results and are never embedded or searched" (a)
5. "Conversations containing this marker anywhere in their content will be archived but not indexed" (a, exclusion marker)
6. "By default, Claude code deletes those files after a month." (b)
7. "exists solely to manage the potential context bloat that comes from reading over previous conversations." (b, on the search subagent)
8. Issue #192: "Corrupt index fails every sync silently for months, and blocks the embedding migration with it" (c, open)
9. Issue #193: "Incremental sync keeps stale exchanges and skips new content after a transcript is truncated or rewritten" (c, open)
10. Issue #194: "Sync reads every changed transcript whole in hasConversationContent (1.6 GB for a 507 MB file)" (c, open)
11. Issue #188: "SessionStart sync has no cooldown: tools that launch claude repeatedly turn the summary backlog into a nonstop Haiku loop" (c, open)
12. Issue #140: "No VACUUM, retention, or TTL anywhere — the index only grows, and deletes never return space to disk" (c, open)
13. Issue #217: "search: order text-mode results by bm25 relevance, not timestamp" (c, open)

## Relevance note

The closest precedent to the user's problem: raw-transcript retrieval with no long-running server. It archives transcripts out of the retention sweep's reach, indexes locally (SQLite + sqlite-vec, local embeddings; text mode also exists), and queries via a skill that dispatches a Haiku search subagent so raw transcript text never enters the main context, plus MCP `search`/`read` tools and a CLI. It indexes Claude Code, Codex and opencode histories. Its open issues are a map of what breaks at the user's scale (a 507 MB transcript, 2 GB corpus): whole-file re-reads, stale incremental state when Claude Code rewrites transcripts, silent index corruption for months, unbounded growth, background summary loops. The author's evidence of benefit is anecdotal (a Claude-written testimonial), not measured.
