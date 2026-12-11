# Anthropic: Effective context engineering for AI agents

- Citation: Anthropic Applied AI team, "Effective context engineering for AI agents", Anthropic Engineering blog, 2025-09-29
- URL: https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- Section "Context retrieval and agentic search": "maintain lightweight identifiers (file paths, stored queries, web links, etc.)"
- Same section: "we increasingly see teams augmenting these retrieval systems with “just in time” context strategies."
- Same section: "Folder hierarchies, naming conventions, and timestamps all provide important signals"
- Same section: "Letting agents navigate and retrieve data autonomously also enables progressive disclosure"
- Same section: "Of course, there's a trade-off: runtime exploration is slower than retrieving pre-computed data."
- Same section (hybrid): "CLAUDE.md files are naively dropped into context up front" ... "while primitives like glob and grep allow it to navigate its environment and retrieve files just-in-time"
- Section "Compaction": "The art of compaction lies in the selection of what to keep versus what to discard"
- Section "Compaction": "as overly aggressive compaction can result in the loss of subtle but critical context"
- Section "Compaction": "One of the safest lightest touch forms of compaction is tool result clearing"
- Section "Structured note-taking": "Structured note-taking, or agentic memory, is a technique where the agent regularly writes notes"
- Opening sections: "Context, therefore, must be treated as a finite resource with diminishing marginal returns."

## Relevance

The vendor's own design guidance for Claude agents endorses exactly the shape a filesystem corpus allows: keep lightweight identifiers (paths) in context, use metadata (folder hierarchy, names, timestamps) as cheap signals, and retrieve just in time. It explicitly names a hybrid (small always-loaded file plus grep/glob) as the Claude Code pattern, and warns that compaction (i.e. summarization) can drop "subtle but critical context", which is the core risk of per-session digests. It also concedes runtime exploration is slower than pre-computed retrieval, the trade-off a derived index addresses. Quotes were extracted via WebFetch; recheck character-for-character before citing.
