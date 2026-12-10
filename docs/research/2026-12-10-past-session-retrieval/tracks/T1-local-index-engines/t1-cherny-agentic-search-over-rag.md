# Source Record: Boris Cherny on agentic search versus RAG in Claude Code (via OfficeChai)

- **Full citation:** OfficeChai, "Claude Researcher Explains How Agentic Search Performed Better Than RAG For Code Generation", quoting Boris Cherny (Claude Code lead, Anthropic) from a video interview. Read 2026-12-10.
- **URL:** https://officechai.com/ai/claude-researcher-explains-how-agentic-search-performed-better-than-rag-for-code-generation/
- **Date accessed:** 2026-12-10
- **Evidence level:** secondary report of a primary spoken statement (interview not watched)
- **Perspective:** institutional (builder of the agent) / contrarian to RAG
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Originally, very early versions of Claude actually used RAG. We indexed the code base, I think using Voyage, just off-the-shelf RAG, and that worked pretty well."
2. "One is that it outperformed everything else by a lot. By a lot. This was surprising."
3. "letting the agent look up information in however many search cycles it needs"

## Key finding

The Claude Code team replaced an embedding index with iterative grep/glob search for code, citing performance plus simplicity, privacy and freshness (the latter reasons per secondary reports). Search results summarizing other coverage note the evidence was "mostly vibes" plus some internal benchmarks. This is evidence about live codebases, which change constantly (staleness cost for an index is high); an append-only transcript archive has the opposite property, so the finding transfers only partially.

Access status: live
