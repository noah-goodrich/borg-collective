# Source: Training-Free Lexical-Dense Fusion for Conversational-Memory Retrieval

**Citation:** Lysenstøen, Christian. arXiv:2606.04194, June 2, 2026 (preprint, single author).
**URL:** https://arxiv.org/abs/2606.04194
**Date accessed:** 2026-12-10
**Perspective category:** Academic (preprint, not peer-reviewed)
**Vendor interest:** Low.

## Verbatim quotes

Location: abstract.

> adds +8.8 to +17.2 points of LoCoMo Hit@1 over late interaction alone across six encoders

> Hit@1 0.752 / NDCG@5 0.829 (e5-large-v2), +11.2 pp over BM25

> the net fusion gain over BM25 is small and not significant

(The last quote refers to LongMemEval-S, described in the abstract as a benchmark where BM25 is strong.)

Location: abstract, per-category pattern.

> helps most on multi-hop and temporal questions but trails BM25 on adversarial ones

## Relevance note

2026 evidence that the BM25-vs-dense answer depends on the benchmark: on LoCoMo, fusing BM25 with dense scoring beats BM25 by about 11 points Hit@1; on LongMemEval-S, fusion adds nothing significant over BM25. This conflicts with LongMemEval's own Table 9 (dense beats BM25 by about 9 points), probably because of different granularity and configuration. Net: hybrid rarely hurts and sometimes helps a lot; BM25 alone is a strong floor on conversational memory. Single-author preprint.
