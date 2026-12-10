# Mem0: Building Production-Ready AI Agents with Scalable Long-Term Memory

- Citation: Prateek Chhikara, Dev Khant, Saket Aryan, Taranjeet Singh, Deshraj Yadav. arXiv:2504.19413, 2025-04-28
- URL: https://arxiv.org/abs/2504.19413 (full text: https://arxiv.org/html/2504.19413)
- Accessed: 2026-12-10
- Perspective: academic / vendor (authors are Mem0 employees)

## Verbatim quotes

- Abstract: "Mem0 achieves 26% relative improvements in the LLM-as-a-Judge metric over OpenAI"
- Abstract: "Mem0 attains a 91% lower p95 latency and saves more than 90% token cost"
- Results: "a full-context method that ingests a chunk of roughly 26,000 tokens still achieves the highest J score (approximately 73%)"
- Results: "Zep's memory graph consumes in excess of 600k tokens."
- Results: Mem0 "occupies only 7k tokens per conversation on an average"

## Key numbers (Table 2, as extracted)

- Overall J: full-context 72.90%, Mem0g 68.44%, Mem0 66.88%, Zep 65.99%

## Relevance

The vendor's own paper shows extraction-based memory trades about 4.5 to 6 points of accuracy for large latency and token savings versus putting the whole (26k-token) history in context. That is the summarize-vs-raw trade-off measured by an interested party. It also shows store size can explode (Zep 600k tokens of graph for a conversation set whose full context is ~26k tokens). LoCoMo scores themselves are contested (card 32).
