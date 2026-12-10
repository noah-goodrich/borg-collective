# Source: Beyond a Million Tokens: Benchmarking and Enhancing Long-Term Memory in LLMs (BEAM)

**Citation:** Tavakoli, Mohammad; Salemi, Alireza; Ye, Carrie; Abdalla, Mohamed; Zamani, Hamed; Mitchell, J. Ross. ICLR 2026 poster. arXiv:2510.27246 (Oct 31, 2025; rev. Feb 21, 2026).
**URL:** https://arxiv.org/abs/2510.27246
**Date accessed:** 2026-12-10
**Perspective category:** Academic (peer-reviewed)
**Vendor interest:** Low (University of Alberta, UMass Amherst).

## Verbatim quotes

Location: abstract.

> long (up to 10M tokens), coherent, and topically diverse conversations

> even LLMs with 1M token context windows (with and without retrieval-augmentation) struggle as dialogues lengthen

> an average improvement of 3.5%-12.69% over the strongest baselines

## Relevance note

One of the few conversational-memory benchmarks whose histories exceed any context window (128K to 10M tokens), which is the regime of a 2 GB transcript archive. Its finding is that neither 1M-token context nor plain RAG solves it, and a structured memory (episodic store + working memory + scratchpad) adds a modest 3.5-12.7%. Abilities tested include contradiction resolution and event ordering, which map to "what did we decide last, and did it change". Mem0's blog claims much larger gains on BEAM; those are vendor claims not found in the paper abstract.
