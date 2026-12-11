# Source Record: LongMemEval (Wu et al., ICLR 2025)

- **Full citation:** Wu, Di, et al. (author list beyond first author not verified in this read; the UCLA Kai-Wei Chang bibliography lists the paper as wu2025longmemeval). "LongMemEval: Benchmarking Chat Assistants on Long-Term Interactive Memory." ICLR 2025. arXiv:2410.10813v2.
- **URL:** https://arxiv.org/html/2410.10813v2
- **Date accessed:** 2026-12-10
- **Evidence level:** peer-reviewed benchmark paper
- **Perspective:** academic
- **Track:** T1 local index engines

## Verified Quote(s)

1. "we choose dense retrieval with the 1.5B Stella V5 model"
2. "yielded an average improvement of 9.4% in recall@k and 5.4% in final accuracy across all models" (fact-augmented keys; the HTML renders k as "kk")
3. "improves recall by an average of 11.3% when using rounds as the value" (time-aware query expansion)
4. "Both dense retrieval embeddings have significantly higher performance than the BM25 sparse retrieval method." (Appendix E.2)
5. "However, expanding the key with facts still gives the greatest performance gain." (Appendix E.2)

Table 9 (LongMemEval_M), Recall@5, key = value:
- Session granularity: BM25 0.634, Contriever 0.723, Stella V5 0.720.
- Round granularity: BM25 0.472, Contriever 0.589, Stella V5 0.660.
With key = value + extracted fact: BM25 session 0.683, round 0.554.

## Key finding

This is the strongest falsifying evidence found against a BM25-only design for conversation recall: on chat-history retrieval, dense retrievers beat BM25 by about 9 points R@5 at session granularity and 12 to 19 points at round (turn) granularity. Two qualifiers: the benchmark is natural-language personal chat, where paraphrase dominates, whereas coding-session queries often contain exact identifiers (PR numbers, file names, error strings) where lexical matching is strong; and the paper's biggest lever is key expansion (indexing extracted facts or summaries alongside raw turns), which helps BM25 too (+5 points session R@5). Session-level documents retrieve better than turn-level for every retriever.

Access status: live
