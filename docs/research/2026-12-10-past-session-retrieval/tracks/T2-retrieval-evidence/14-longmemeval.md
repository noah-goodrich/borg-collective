# Source: LongMemEval: Benchmarking Chat Assistants on Long-Term Interactive Memory

**Citation:** Wu, Di; Wang, Hongwei; Yu, Wenhao; Zhang, Yuwei; Chang, Kai-Wei; Yu, Dong. ICLR 2025. arXiv:2410.10813 (v2, March 4, 2025).
**URL:** https://arxiv.org/abs/2410.10813 (full text: https://arxiv.org/html/2410.10813v2)
**Date accessed:** 2026-12-10
**Perspective category:** Academic (peer-reviewed)
**Vendor interest:** Low (Tencent AI Lab / UCLA authors; no product).

## Verbatim quotes

Location: abstract.

> information extraction, multi-session reasoning, temporal reasoning, knowledge updates, and abstention

> fact-augmented key expansion for indexing

> time-aware query expansion for refining the search scope

Location: introduction.

> improving the memory recall for temporal reasoning by 6.8%∼11.3% when a strong LLM is employed for query expansion

> long-context LLMs show a 30%∼60% performance drop on LongMemEvalS

Location: Section 5.3.

> yielded an average improvement of 9.4% in recall@k and 5.4% in final accuracy across all models

Location: Appendix E.2 (retriever comparison, Table 9).

> Both dense retrieval embeddings have significantly higher performance than the BM25 sparse retrieval method.

## Numbers

- Table 3(b), GPT-4o, no Chain-of-Note: oracle (only the relevant sessions) 0.870 vs full LongMemEval_S history (about 115k tokens) 0.606, a 30.3% drop.
- Table 9, Metric@5, session values, key = value: Recall@5 BM25 0.634, Contriever 0.723, Stella V5 1.5B 0.720. With fact-augmented keys: BM25 0.683, Contriever 0.762, Stella 0.732.

## Relevance note

The most directly applicable peer-reviewed benchmark: chat histories, "what did I say/decide" questions, and an explicit temporal-reasoning category. Three findings matter. (1) Stuffing about 115k tokens of history costs GPT-4o 30% accuracy versus giving it only the relevant sessions. (2) On chat history, dense retrievers beat BM25 by about 9 points Recall@5 — the vocabulary-mismatch penalty for lexical search, measured. (3) Cheap index-time and query-time tricks pay: adding extracted facts to the index keys (+9.4% recall) and turning time phrases into a date filter (+6.8 to 11.3% temporal recall). Caveat: other 2026 work reports BM25 strong on LongMemEval-S under different settings (see Lysenstøen record), so the BM25 gap depends on configuration.
