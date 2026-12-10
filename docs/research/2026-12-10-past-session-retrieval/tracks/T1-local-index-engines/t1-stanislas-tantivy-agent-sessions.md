# Source Record: Stanislas, "A TUI to index and search coding agent sessions"

- **Full citation:** Stanislas (stanislas.blog). "tui-index-search-coding-agent-sessions", blog post, January 2026. Read 2026-12-10.
- **URL:** https://stanislas.blog/2026/01/tui-index-search-coding-agent-sessions/
- **Date accessed:** 2026-12-10
- **Evidence level:** experience report with own measurements
- **Perspective:** boots-on-the-ground
- **Track:** T1 local index engines

## Verified Quote(s)

1. "The TUI would visibly lag while typing." (RapidFuzz attempt)
2. Query times "from ~0.5ms to ~50ms on my laptop" (Tantivy)
3. "It's not very robust (I could bump the version to the same number into two concurrent PRs)" (schema versioning)
4. The author "couldn't find a way to get the expanded terms." (fuzzy highlight)

Facts (not quotes): index 18.8 MB for 1,152 sessions / 29,676 messages; incremental re-index by file mtime; filters `agent:`, `date:`, `dir:` parsed out of the query string; SQLite FTS5 rejected because trigram matching is not edit-distance fuzzy; Tantivy via Python bindings chosen for Levenshtein fuzzy queries.

## Key finding

An independent builder indexed ~30k agent messages into an 18.8 MB Tantivy index (messages only, not tool output) with sub-50 ms queries and mtime-based incremental updates. The decisive feature that drove Tantivy over FTS5 was typo-tolerant fuzzy matching for a human typist; an LLM caller does not typo, which weakens that reason for this use case. The small index size implies the author indexed message text, not tool results, which is itself evidence for aggressive normalization.

Access status: live
