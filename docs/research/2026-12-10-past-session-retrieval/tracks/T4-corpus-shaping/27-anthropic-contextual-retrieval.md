# Anthropic: Introducing Contextual Retrieval

- Citation: Anthropic, "Introducing Contextual Retrieval", 2024-09-19
- URL: https://www.anthropic.com/news/contextual-retrieval
- Accessed: 2026-12-10
- Perspective: institutional/vendor

## Verbatim quotes

- "Contextual Retrieval solves this problem by prepending chunk-specific explanatory context to each chunk before embedding."
- "Contextual Embeddings reduced the top-20-chunk retrieval failure rate by 35%"
- "Combining Contextual Embeddings and Contextual BM25 reduced the top-20-chunk retrieval failure rate by 49%"
- "Reranked Contextual Embedding and Contextual BM25 reduced the top-20-chunk retrieval failure rate by 67%"
- "the one-time cost to generate contextualized chunks is $1.02 per million document tokens"
- "If your knowledge base is smaller than 200,000 tokens (about 500 pages of material)"

## Relevance

Measured evidence for "augment the key, keep the value": a short LLM-written context line prepended to each raw chunk (not replacing it) cut retrieval failures by 35 to 67%, including for plain BM25 (keyword) search, which is the family sqlite FTS5 belongs to. A per-session digest line prepended to or stored alongside each transcript chunk is the same move. Also gives a measured LLM enrichment cost at ingest. Failure-rate baseline 5.7% -> 1.9% on Anthropic's own datasets, not session logs.
