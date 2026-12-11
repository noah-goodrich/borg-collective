# Source Record: Letta, "Benchmarking AI Agent Memory: Is a Filesystem All You Need?"

- **Full citation:** Letta Research blog, "Benchmarking AI Agent Memory: Is a Filesystem All You Need?", 12 August 2025. Original returned HTTP 403 to the fetcher; quotes taken from a labeled republication (Aktagon Signals, "AI-generated & human-reviewed", links to letta.com). Read 2026-12-10.
- **URL:** https://www.letta.com/blog/benchmarking-ai-agent-memory (original, 403) ; https://signals.aktagon.com/articles/2026/02/benchmarking-ai-agent-memory-is-a-filesystem-all-you-need/ (republication used)
- **Date accessed:** 2026-12-10
- **Evidence level:** vendor research blog via secondary republication (quotes must be rechecked against the original)
- **Perspective:** practitioner/vendor
- **Track:** T1 local index engines

## Verified Quote(s)

From the republication, not the original:
1. "Result: 74.0% accuracy"
2. "`grep` for text matching"
3. "`search_files` for semantic search"
4. "agent capabilities matter more than retrieval mechanisms,"

## Key finding

On LoCoMo, an agent with file tools reached 74.0% versus Mem0's reported 68.5% (Mem0 later reported a higher score from a rewritten pipeline, per a Towards AI article surfaced in search, not read). Important nuance against the "grep is enough" reading: the tool set included a semantic `search_files`, not grep alone. LoCoMo conversations are small relative to a 2 GB corpus, so this is evidence about the agent loop, not about scale.

Access status: original blocked (403); republication live
