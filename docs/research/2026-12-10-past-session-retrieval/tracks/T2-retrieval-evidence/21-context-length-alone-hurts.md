# Source: Context Length Alone Hurts LLM Performance Despite Perfect Retrieval

**Citation:** Du, Yufeng; Tian, Minyang; Peng, Hao; et al. Findings of EMNLP 2025. arXiv:2510.05381 (Oct 6, 2025).
**URL:** https://arxiv.org/abs/2510.05381v1 (ACL Anthology: https://aclanthology.org/2025.findings-emnlp.1264)
**Date accessed:** 2026-12-10
**Perspective category:** Academic (peer-reviewed)
**Vendor interest:** Low.

## Verbatim quotes

Location: abstract.

> degrades substantially (13.9%--85%) as input length increases

> well within the models' claimed lengths

> minimally distracting whitespace

> recite the retrieved evidence before attempting to solve the problem

> up to 4% on an already strong baseline

## Relevance note

Separates "can the model find it" from "does length hurt anyway": even when the relevant evidence is retrieved perfectly, and even when the padding is whitespace or masked out, accuracy drops 13.9% to 85% as input grows. So loading a large haystack has a cost beyond missing the needle. The proposed mitigation (have the model restate the evidence first, turning a long task into a short one) is the same shape as a search subagent returning a short excerpt.
