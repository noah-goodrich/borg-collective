# Source: Letta, "Benchmarking AI Agent Memory: Is a Filesystem All You Need?"

**Citation:** Letta. Letta blog (Research), August 12, 2025.
**URL (primary, HTTP 403 to fetcher):** https://www.letta.com/blog/benchmarking-ai-agent-memory
**URL (secondary write-up used for quotes):** https://signals.aktagon.com/articles/2026/02/benchmarking-ai-agent-memory-is-a-filesystem-all-you-need/
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (Letta sells an agent/memory platform)
**Vendor interest:** High. Letta competes with Mem0; the comparison number for Mem0 is Mem0's self-reported figure, not a rerun.
**Quote provenance warning:** the primary page returned 403. Quotes below are as reproduced by the Aktagon write-up and must be citation-checked against the Letta page.

## Verbatim quotes (as reproduced by secondary)

> Result: 74.0% accuracy

> The agent runs on GPT-4o mini with minimal constraints

> `grep` for text matching

> `search_files` for semantic search

> significantly above the 68.5% reported by specialized memory tool Mem0

> Current benchmarks like LoCoMo focus on retrieval rather than dynamic memory management.

> agent tool-use capabilities more important than specific retrieval mechanisms

## Relevance note

The headline "filesystem beats specialized memory" result. Important nuance often dropped in retellings: the agent had a semantic search tool (`search_files`) as well as grep, so this is agentic hybrid search over files, not grep alone. 74.0% is roughly equal to the full-context score Mem0's own paper reports on LoCoMo (72.9%), meaning the filesystem agent matched "just stuff everything" on a corpus small enough to stuff (about 26k tokens per conversation). LoCoMo's answer key and judge have documented problems (see the Penfield audit record). No independent reproduction found.
