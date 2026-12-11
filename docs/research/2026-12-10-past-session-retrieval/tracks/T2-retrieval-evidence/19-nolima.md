# Source: NoLiMa: Long-Context Evaluation Beyond Literal Matching

**Citation:** Modarressi, Ali; Deilamsalehy, Hanieh; Dernoncourt, Franck; Bui, Trung; Rossi, Ryan A.; Yoon, Seunghyun; Schütze, Hinrich. ICML 2025. arXiv:2502.05167 (v1 Feb 7, 2025; v3 Jul 9, 2025).
**URL:** https://arxiv.org/abs/2502.05167
**Date accessed:** 2026-12-10
**Perspective category:** Academic (peer-reviewed)
**Vendor interest:** Low (Adobe Research co-authors).

## Verbatim quotes

Location: abstract.

> questions and needles have minimal lexical overlap, requiring models to infer latent associations

> We evaluate 13 popular LLMs that claim to support contexts of at least 128K tokens.

> 11 models drop below 50% of their strong short-length baselines

> experiences a reduction from an almost-perfect baseline of 99.3% to 69.7%

> can exploit existing literal matches between the needle and haystack to simplify the task

## Relevance note

Shows that long-context "needle" success leans on literal word overlap, the same crutch grep uses. When the question is a paraphrase of the stored fact, 11 of 13 models fall below half their short-context score by 32K tokens; GPT-4o falls from 99.3% to 69.7%. So paraphrase defeats both grep and long-context stuffing; neither is a fix for vocabulary mismatch. Only a retriever that handles paraphrase (dense embeddings, query expansion by the agent, or index-time keyword expansion) addresses it.
