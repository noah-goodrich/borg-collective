# Source: Is Complex Agentic Memory Always Needed? Naive RAG Is Stronger Than We Thought

**Citation:** Bao, Zhengye; Zhang, Shengtao; Zhang, Haokai; Lou, Shiqi; Wen, Muning; Luo, Minnan. arXiv:2610.30755, October 22, 2026 (preprint).
**URL:** https://arxiv.org/abs/2610.30755 (full text: https://arxiv.org/html/2610.30755)
**Date accessed:** 2026-12-10
**Perspective category:** Academic (preprint); contrarian toward the memory-product field
**Vendor interest:** Low.

## Verbatim quotes

Location: abstract.

> a naive RAG baseline using dense retrieval and reranking over raw history

> ranks first among the compared memory systems in six of seven benchmark-model settings

> the strongest compared agentic memory system by 0.13-5.53 points

Location: results discussion (MEME, DeepSeek-V4-Flash).

> Full-context leads Raw-RAG by 19.98 points in that setting.

Location: cost discussion (Raw-RAG add+search time vs memory systems that build facts/summaries/graphs, which took 2.9-8.8 hours and 21.6-109.3M LLM tokens).

> versus 12 minutes for Raw-RAG

## Relevance note

Large 2026 comparison (Mem0, A-MEM, MemOS, EverMemOS, MemMachine and others; LoCoMo, LongMemEval, MEME, MemoryAgentBench): plain dense retrieval + cross-encoder rerank over raw history beat or tied every structured memory system, while costing minutes instead of hours of LLM extraction. Supports the prior lesson that a knowledge-graph memory layer did not earn its keep, and says the useful part is cheap retrieval over raw text. It is also evidence for dense+rerank (not BM25 or grep) as the strong naive baseline; BM25 was not tested. Full-context still won by about 20 points in one setting, so stuffing remains the ceiling where it fits.
