# Source Record: Anthropic, "Introducing Contextual Retrieval"

- **Full citation:** Anthropic, "Introducing Contextual Retrieval", engineering/news post, September 2024. Read 2026-12-10.
- **URL:** https://www.anthropic.com/news/contextual-retrieval
- **Date accessed:** 2026-12-10
- **Evidence level:** vendor research post with internal benchmark
- **Perspective:** institutional/vendor
- **Track:** T1 local index engines

## Verified Quote(s)

1. "Contextual Embeddings reduced the top-20-chunk retrieval failure rate by 35%"
2. "Combining Contextual Embeddings and Contextual BM25 reduced the top-20-chunk retrieval failure rate by 49%"
3. "Reranked Contextual Embedding and Contextual BM25 reduced the top-20-chunk retrieval failure rate by 67%"
4. "While embedding models excel at capturing semantic relationships, they can miss crucial exact matches."
5. "It's particularly effective for queries that include unique identifiers or technical terms."
6. "If your knowledge base is smaller than 200,000 tokens"; "you can just include the entire knowledge base in the prompt"

## Key finding

Vendor evidence that hybrid lexical plus dense retrieval beats either alone, and that BM25 is what catches exact identifiers such as error codes. Each stage (context prefixing, BM25, reranker) added a measurable improvement. The corpus here is orders of magnitude above the 200k-token "just put it in the prompt" threshold, so retrieval of some kind is warranted.

Access status: live
