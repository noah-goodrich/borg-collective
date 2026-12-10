# Source: Mem0: Building Production-Ready AI Agents with Scalable Long-Term Memory

**Citation:** Chhikara, Prateek; Khant, Dev; Aryan, Saket; Singh, Taranjeet; Yadav, Deshraj. arXiv:2504.19413, April 28, 2025.
**URL:** https://arxiv.org/abs/2504.19413 (results table: https://arxiv.org/html/2504.19413v1)
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (Mem0 sells the system)
**Vendor interest:** High.

## Verbatim quotes

Location: abstract.

> Mem0 attains a 91% lower p95 latency and saves more than 90% token cost

Location: Section 4.3.

> a full-context method that ingests a chunk of roughly 26,000 tokens still achieves the highest J score

## Numbers (Table 2, overall LLM-as-a-Judge J on LoCoMo)

- Full-context: 72.90%
- Mem0 graph variant: 68.44%
- Mem0: 66.88%
- Zep: 65.99%
- Best RAG (k=2, 256-token chunks): 60.97%
- LangMem: 58.10%
- OpenAI memory: 52.90%

## Relevance note

The memory vendor's own table shows that putting the whole conversation in context beats every memory system, including its own, on accuracy when the history is about 26k tokens. The memory system's case is cost and latency (over 90% fewer tokens), not accuracy. Directly relevant to the "stuff it or retrieve it" question: below some corpus size, stuffing wins on quality; retrieval wins on cost. A borg checkpoint set for one repository may be in the stuffable range; the 2 GB transcript archive is not.
