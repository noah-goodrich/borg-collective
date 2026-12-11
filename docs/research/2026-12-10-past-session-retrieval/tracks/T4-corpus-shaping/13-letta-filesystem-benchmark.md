# Letta: Benchmarking AI Agent Memory: Is a Filesystem All You Need?

- Citation: Letta, research blog post, 2025-08-12 (primary returned HTTP 403 to the fetcher; content taken from search-engine extracts and a secondary summary)
- URL (primary): https://www.letta.com/blog/benchmarking-ai-agent-memory
- URL (secondary): https://signals.aktagon.com/articles/2026/02/benchmarking-ai-agent-memory-is-a-filesystem-all-you-need/ (Aktagon Signals, 2026-02-01, AI-generated and human-reviewed summary)
- Accessed: 2026-12-10
- Perspective: practitioner / vendor; contrarian to dedicated memory stores

## Verbatim quotes

- Primary, as returned in search extract (not directly fetched; verify): "achieves 74.0% on LoCoMo with GPT-4o mini and minimal prompt tuning, significantly above Mem0's reported 68.5% score for their top-performing graph variant"
- Secondary (Aktagon's words, not Letta's): "Agents excel at using familiar tools likely present in their training data."
- Secondary (Aktagon's words): "agent capabilities matter more than retrieval mechanisms."

## Relevance

A memory-company's own experiment found that conversation history dumped into plain files, searched with grep plus semantic search_files, beat a dedicated extraction-memory product on LoCoMo. Supports keeping raw files and investing in agent-friendly navigation rather than a maintained memory store. Caveats: single vendor run, not independently reproduced; Mem0 later published a higher LoCoMo number from a rewritten pipeline; LoCoMo validity is contested (card 32). Primary text not verified because of the 403.
