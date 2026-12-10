# Vectara Hallucination Leaderboard (HHEM)

- Citation: Vectara, hallucination-leaderboard repository README, "Last updated on November 30, 2026"
- URL: https://github.com/vectara/hallucination-leaderboard/
- Accessed: 2026-12-10
- Perspective: institutional/vendor (independent of model vendors); falsification evidence

## Verbatim quotes

- "This evaluates how often an LLM introduces hallucinations when summarizing a document."
- "Last updated on November 30, 2026"
- Rows (Model | Hallucination Rate | Factual Consistency | Answer Rate | Avg Summary Length):
  - "anthropic/claude-haiku-4-5-20251001 | 9.8 % | 90.2 % | 99.5 % | 115.1 |"
  - "anthropic/claude-opus-5-5 | 9.9 % | 90.1 % | 99.7 % | 192.1 |"
  - "anthropic/claude-sonnet-4-6 | 10.6 % | 89.4 % | 99.9 % | 114.7 |"
  - "antgroup/finix_s1_32b | 1.8 % | 98.2 % | 99.5 % | 172.4 |" (best overall)

## Relevance

Current measured base rate for summary unfaithfulness: Claude models introduce content not supported by the source in roughly 10% of document summaries under HHEM on the current (harder) dataset. That is per-summary, not per-claim, and HHEM is a classifier, so it overcounts benign inferences; earlier dataset versions showed Claude at about 4 to 4.5%. Either way, a per-session digest corpus of ~1,600 sessions should be expected to contain a non-trivial number of digests with at least one unsupported statement, which argues for digests that carry provenance pointers and are never the only copy.
