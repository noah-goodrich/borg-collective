# claude-mem tested: perfect recall but at a cost of 5,200 tokens per request

- Citation: Ishank Choudhary, HackerNoon, 2026-11-18
- URL: https://hackernoon.com/claude-mem-tested-perfect-recall-but-at-a-cost-of-5200-tokens-per-request
- Accessed: 2026-12-10
- Perspective: boots-on-the-ground

## Verbatim quotes

- "Every request also carried about 5,200 extra tokens."
- "Recall was perfect, and that is the headline."
- "Seven tool calls were never turned into observations, and the summary only appeared after I re-sent the summarize request."
- "the end-of-session summary was written only once in three runs."

## Method summary

claude-mem v15.18.1 with OpenCode and free-tier models; a decision set in session 1 needed in session 2; three conditions x three runs (memory / no memory / no memory but rule re-typed). Memory runs used about 126k context tokens vs about 66k when the rule was re-typed. Memory did not reduce code exploration.

## Relevance

Small-n (3 runs per arm) but concrete field test of automatic session digests: recall of the one planted decision worked, but the automatic end-of-session summary was produced in only 1 of 3 runs and 7 tool calls were never captured. Shows that "automatic" end-of-session digesting is itself a reliability problem (async worker, timeouts), and that injecting memory at session start has a standing per-request token cost. Free-tier models may exaggerate the failure rate relative to Claude.
