# Chroma: Context Rot: How Increasing Input Tokens Impacts LLM Performance

- Citation: Kelly Hong, Anton Troynikov, Jeff Huber. Chroma Technical Report, 2025-07-14
- URL: https://www.trychroma.com/research/context-rot
- Accessed: 2026-12-10
- Perspective: practitioner/vendor research

## Verbatim quotes

- "We observe that model performance varies significantly as input length changes, even on simple tasks."
- "Even a single distractor reduces performance relative to the baseline."
- "Surprisingly, we find that structural coherence consistently hurts model performance."

## Relevance

Evaluated 18 LLMs. Directly answers the "load gazillions of tokens to find a needle" option: longer inputs and near-miss distractors degrade accuracy even when the needle is present. Session history is dense with distractors (the same topic discussed across many sessions, superseded decisions). Supports shaping that narrows what is loaded (filter-then-read) and explicit supersession so stale near-duplicates are not read as current. Vendor (vector DB company) has an interest in retrieval over long context.
