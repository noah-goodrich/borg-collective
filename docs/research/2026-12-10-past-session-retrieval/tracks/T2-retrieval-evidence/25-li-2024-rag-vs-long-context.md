# Source: Retrieval Augmented Generation or Long-Context LLMs? A Comprehensive Study and Hybrid Approach

**Citation:** Li, Zhuowan; Li, Cheng; Zhang, Mingyang; Mei, Qiaozhu; Bendersky, Michael. EMNLP 2024 Industry. arXiv:2407.16833 (Jul 23, 2024; rev. Oct 17, 2024).
**URL:** https://arxiv.org/abs/2407.16833
**Date accessed:** 2026-12-10
**Perspective category:** Academic/institutional; contrary evidence (pro long context)
**Vendor interest:** Medium. Google DeepMind authors; Google markets long-context Gemini.

## Verbatim quotes

Location: abstract.

> when resourced sufficiently, LC consistently outperforms RAG in terms of average performance

> However, RAG's significantly lower cost remains a distinct advantage.

> Self-Route significantly reduces the computation cost while maintaining a comparable performance to LC.

## Relevance note

The main academic counterweight to the context-rot sources: on document QA with corpora that fit in the window, long context beats RAG on average; RAG wins on cost. The proposed Self-Route (try retrieval first, fall back to long context when the model judges retrieval insufficient) is a cascade design. Applies only where the corpus fits; does not apply to a multi-GB archive.
