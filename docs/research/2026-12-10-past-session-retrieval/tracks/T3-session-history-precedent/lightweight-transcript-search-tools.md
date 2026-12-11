# Source Card: Lightweight transcript search tools (omnirecall, alexop skill, claude-conversation-extractor, ccusage, history MCP servers)

**Citation:**
- (a) Spence, Scott. "omnirecall - Search Your Claude Code, Codex and Pi Sessions in One Place." scottspence.com, 2026-09-24.
- (b) Alex (alexop.dev). "How I Built a Skill That Lets Me Talk to Claude's Conversation Memory." 2026-01-17.
- (c) ZeroSumQuant. "claude-conversation-extractor." GitHub, MIT, ~699 stars, 33 open issues, 18 commits.
- (d) ryoppippi. "ccusage." GitHub, ~19.8k stars, 9 open issues.
- (e) Web search result cluster for Claude history MCP servers: claude-historian-mcp (vvkmnn), claude-code-history-mcp (yudppp), ticpu/claude-conversation-search-mcp, claudex (kunwar-shah). Titles/snippets only, not read in full.

**URL:** (a) https://scottspence.com/posts/omnirecall-search-claude-code-codex-and-pi-sessions (b) https://alexop.dev/posts/building-conversation-search-skill-claude-code (c) https://github.com/ZeroSumQuant/claude-conversation-extractor (d) https://github.com/ryoppippi/ccusage (e) https://cdn.jsdelivr.net/gh/vvkmnn/claude-historian-mcp@master/README.md ; https://github.com/kunwar-shah/claudex ; https://github.com/ticpu/claude-conversation-search-mcp

**Date accessed:** 2026-12-10

**Perspective category:** Practitioner

**Quote fidelity:** extracted by WebFetch summarizer (a-d) or search snippet (e); verify

## Verbatim quotes

1. "It reads Claude Code, Pi and Codex session histories into one local SQLite database, including Claude Code's subagent sessions." (a)
2. "Search uses SQLite FTS5." (a)
3. "Agents are good with a CLI, and `--help` on each command tells them what they need." (a)
4. "`sync` picks up new conversations. It never runs automatically," (a, limitation)
5. "Three tools for three agents meant I had to remember which agent I'd used before I could find anything." (a, motivation)
6. "The search algorithm tokenizes the query and content, then calculates relevance scores with weighted boosts." (b; no persistent index, query-time scan of JSONL)
7. "Export Claude Code conversations before they're deleted" (c)
8. "Analyze coding (agent) CLI token usage and costs from local data." (d)

## Key numbers

- omnirecall first sync: "7,102 transcript files" read, yielding "2,492 sessions and 64,825 messages" (a).

## Relevance note

The long tail of the market converges on a simple shape: a CLI (or a skill wrapping a CLI) over a local SQLite FTS5 database or a query-time scan of the JSONL, with manual or hook-triggered sync and no daemon. omnirecall is the closest public analogue to "SQLite FTS5 as a disposable derived cache, queried by the agent through a CLI", with messages-only by default and tool output opt-in (`--kind all`), plus compact JSON output for agents. The alexop skill shows the zero-index end (score at query time, weight summaries 3x and user messages 1.5x). claude-conversation-extractor and ccusage show that "read the JSONL" tools are popular (ccusage ~19.8k stars) but serve export and cost, not recall. The MCP-server variants exist in numbers but none showed adoption or measurement in what was read. None of these report recall or usefulness measurements.
