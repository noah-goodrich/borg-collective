# Diagnosing Retrieval vs. Utilization Bottlenecks in LLM Agent Memory

- Citation: Boqin Yuan, Yue Su, Kun Yao. arXiv:2603.02473, 2026-03-02 (v2 2026-04-12)
- URL: https://arxiv.org/abs/2603.02473
- Accessed: 2026-12-10
- Perspective: academic; contrarian/falsification

## Verbatim quotes

- Abstract: "Raw chunked storage, which requires zero LLM calls, matches or outperforms expensive lossy alternatives"
- Abstract: "average accuracy spans 20 points across retrieval methods (57.1% to 77.2%)"
- Abstract: "only 3-8 points across write strategies"

## Relevance

A factorial study on LoCoMo crossing write strategies (raw chunks, Mem0-style fact extraction, MemGPT-style summarization) with retrieval methods. Writing summaries/facts at ingest did not beat storing raw chunks, and the choice of retrieval method moved accuracy 3 to 6 times more than the choice of write strategy. Directly cuts against investing in an LLM digest layer as the primary lever; suggests the cheap-to-find property comes more from how you search than from how you pre-shape. Preprint, LoCoMo-based (benchmark validity contested, card 32).
