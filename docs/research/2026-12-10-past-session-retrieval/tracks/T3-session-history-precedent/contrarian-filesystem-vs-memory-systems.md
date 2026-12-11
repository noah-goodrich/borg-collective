# Source Card: Filesystem-vs-memory-system debate (Letta LoCoMo result, Boschi critique, Cherny agentic-search remarks)

**Citation:**
- (a) Letta. "Benchmarking AI Agent Memory: Is a Filesystem All You Need?" letta.com, 2025-08-12. Original returned HTTP 403; quotes taken from the Aktagon Signals summary (2026-02).
- (b) Boschi, Nicolò. "File-based agent memory: great demo, good luck in production." Buttondown newsletter, 2026-02-02. Author discloses he builds Hindsight, a structured memory system.
- (c) Boris Cherny (Claude Code lead) remarks that Claude Code dropped RAG plus a local vector DB for agentic search; reported secondhand (OfficeChai; Huxiu transcript), not verified against the original podcast.

**URL:** (a) https://www.letta.com/blog/benchmarking-ai-agent-memory ; https://signals.aktagon.com/articles/2026/02/benchmarking-ai-agent-memory-is-a-filesystem-all-you-need/ (b) https://buttondown.com/nicoloboschi/archive/file-based-agent-memory-great-demo-good-luck-in/ (c) https://officechai.com/ai/claude-researcher-explains-how-agentic-search-performed-better-than-rag-for-code-generation/ ; https://m.huxiu.com/article/4871341.html?type=text

**Date accessed:** 2026-12-10

**Perspective category:** Academic-adjacent/vendor benchmark (a), Contrarian (b), Institutional practitioner (c)

**Quote fidelity:** (a) secondary summary, (b) extracted by WebFetch summarizer, (c) search-snippet only. All need verification; (c) is the weakest.

## Verbatim quotes

1. "Result: 74.0% accuracy - significantly above the 68.5% reported by specialized memory tool Mem0." (a, via Aktagon)
2. "Agents excel at using familiar tools likely present in their training data." (a, via Aktagon)
3. "I've seen this pattern repeatedly: an agent works great on a 50-file project, then falls apart on a 500-file codebase." (b)
4. "Early versions of Claude Code used RAG+a local vector database, but we found pretty quickly that agentic search generally works better." (c, secondhand transcript quote via search snippet)

## Relevance note

Two-sided evidence on whether a plain filesystem plus grep is enough. Letta's result (an agent with grep/search_files/open/close over a file beat a dedicated memory product on LoCoMo) and Cherny's account of Claude Code abandoning vector RAG both support "files plus agentic search" and both weigh against embeddings for this user, matching the user's own null semantic-recall result. The counter-position (Boschi, with a disclosed conflict of interest; also critics noting LoCoMo does not score knowledge updates, and a reported 2026 Mem0 rerun at 92.5% that was not verified here) is that plain files break down on temporal, multi-hop and large-corpus queries. This is the falsification target for the "just grep" answer: the user's corpus is 2 GB, past the scale Letta tested, so the debate is about where grep stops working, not whether it works at all.
