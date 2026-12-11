# Source: Chroma, "Context Rot: How Increasing Input Tokens Impacts LLM Performance"

**Citation:** Hong, Kelly; Troynikov, Anton; Huber, Jeff. Chroma Research, July 14, 2025.
**URL:** https://www.trychroma.com/research/context-rot (redirected from research.trychroma.com/context-rot)
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (technical report with released code)
**Vendor interest:** High. Chroma sells a retrieval database; a finding that long context degrades favors retrieval.

## Verbatim quotes

> we evaluate 18 LLMs

> model performance degrades as input length increases, often in surprising and non-uniform ways

Location: LongMemEval experiment.

> Focused prompts average to ~300 tokens

> These prompts average out to ~113k tokens.

> Across all models, we see significantly higher performance on focused prompts compared to full prompts.

Location: distractor experiments.

> Even a single distractor reduces performance relative to the baseline (needle only).

Location: needle-question similarity.

> Lower similarity needle-question pairs increases the rate of performance degradation.

Location: haystack structure.

> Surprisingly, we find that structural coherence consistently hurts model performance.

## Relevance note

Direct evidence against loading many tokens to find one fact. On LongMemEval chat histories, every one of 18 models did significantly better given about 300 relevant tokens than about 113k tokens of full history. Distractors (similar but wrong content, which is exactly what months of sessions discussing the same topic contain) hurt further, and low lexical similarity between question and answer makes long context degrade faster. The vendor interest is real but the code is published.
