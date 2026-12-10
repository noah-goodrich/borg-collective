# Source: BM25 Wins at Scale: A Scaling Study of Retrieval-Augmented Generation Paradigms

**Citation:** Wang, Pengyu; Xu, Benfeng; Wang, Shaohan; Du, Mingxuan; Zeng, Xin; Wu, Huarui; Zhang, Lei; Zhang, Licheng. arXiv:2607.26497 v3, July 31, 2026 (preprint).
**URL:** https://arxiv.org/html/2607.26497v3
**Date accessed:** 2026-12-10
**Perspective category:** Academic (preprint); the deliberate falsification hit for "agentic grep is enough"
**Vendor interest:** Low.

## Verbatim quotes

Location: setup.

> 28 strictly nested tiers spanning roughly 450-fold

> Use list_dir to orient, grep to locate relevant documents by keyword, and read_doc to read them.

Location: headline result.

> At full scale, BM25 retains 50.5, versus 30.7 for File-System Agent and 29.9 for DenseRAG.

> Around 10 million corpus tokens, BM25 overtakes it and leads at every larger shared tier.

Location: matched control.

> Replacing raw search with BM25 raises the full-scale agent from 36.9 to 69.4.

Location: cost.

> costs 39 times more query tokens at the bedrock

## Relevance note

The single most decision-relevant result for this track. On an enterprise corpus grown from 1,144 to 511,959 documents, a grep-and-read file agent leads only at the smallest sizes; above roughly 10M corpus tokens BM25 beats it, and the agent costs about 39x more query tokens. Giving the same agent loop a ranked BM25 tool instead of raw grep nearly doubles its score (36.9 to 69.4). The 2 GB transcript archive is well above 10M tokens even after stripping tool output. Limits: one reader model (Qwen3.6-27B), one run per question, an 80-call budget, enterprise documents rather than chat logs, and BM25 contributed to the gold-label pool.
