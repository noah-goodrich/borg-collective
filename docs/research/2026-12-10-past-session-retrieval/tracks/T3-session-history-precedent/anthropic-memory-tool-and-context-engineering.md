# Source Card: Anthropic API memory tool docs and "Effective context engineering" post

**Citation:** (a) Anthropic. "Memory tool." Claude Platform docs (tool type `memory_20250818`). (b) Anthropic Applied AI. "Effective context engineering for AI agents." Anthropic Engineering blog (2025).

**URL:** (a) https://platform.claude.com/docs/en/agents-and-tools/tool-use/memory-tool (b) https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents

**Date accessed:** 2026-12-10

**Perspective category:** Institutional/vendor

**Quote fidelity:** (a) direct page text; (b) extracted by WebFetch summarizer, verify

## Verbatim quotes

1. "Memory supports just-in-time context retrieval. Rather than loading all relevant information up front, an agent records what it learns in memory files and reads them back on demand." (a, intro)
2. "The memory tool operates client-side: Claude requests file operations, and your application runs them." (a, intro)
3. "IMPORTANT: ALWAYS VIEW YOUR MEMORY DIRECTORY BEFORE DOING ANYTHING ELSE." (a, "Prompting guidance", auto-added system prompt text)
4. "Periodically delete memory files that haven't been accessed in a long time." (a, "Memory expiration")
5. "For software projects that span multiple agent sessions, set up memory files deliberately instead of writing them ad hoc as work progresses." (a, "Multisession software development pattern")
6. "primitives like glob and grep allow it to navigate its environment and retrieve files just-in-time" (b, on Claude Code's hybrid model)
7. "maintain lightweight identifiers (file paths, stored queries, web links, etc.)" (b, just-in-time strategy)

## Relevance note

Anthropic's API memory tool is a file CRUD interface (view/create/str_replace/insert/delete/rename) over a `/memories` directory, with no search command: retrieval is directory listing plus reading. It is an API feature for custom agents, not a Claude Code feature, but it shows the vendor's design stance: files, just-in-time reads, deliberate structured progress files written at session end (the same shape as borg checkpoints), and expiry. The context-engineering post states the same stance for Claude Code itself (grep/glob just-in-time plus a small up-front CLAUDE.md). Neither source offers a measured recall benefit.
