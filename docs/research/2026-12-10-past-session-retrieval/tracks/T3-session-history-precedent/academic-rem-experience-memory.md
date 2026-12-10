# Source Card: REM, experience memory for coding agents (arXiv 2610.27377)

**Citation:** Chen, Xinyi Lisa; Herrero-Vidal, Pedro; Chen, Xiaohan; Yu, Xiaojing; Liu, Cris; Song, Bingqing; Xu, Bin; Khan, Suleiman A.; Chen, You-Lin. "REM: What to Store, When to Recall, What to Forget in Experience Memory for Coding Agents." arXiv:2610.27377, submitted 2026-10-19.

**URL:** https://arxiv.org/abs/2610.27377

**Date accessed:** 2026-12-10

**Perspective category:** Academic

**Quote fidelity:** abstract, extracted by WebFetch summarizer; verify. Full paper not read.

## Verbatim quotes

1. "the document is injected at the start of the task" (abstract)
2. "the costlier implementation record is withheld until an in-loop gate detects the agent struggling." (abstract)
3. "Ablating any of the three decisions reduces resolution." (abstract)
4. "Injecting the same experience as a summary or raw trajectory, even when oracle-retrieved, does not." (abstract; i.e., does not improve resolution)

## Relevance note

Academic support for two design points. First, what is stored matters more than retrieval: raw trajectories (the equivalent of transcripts) or generic summaries did not help even with perfect (oracle) retrieval, while a purpose-built distilled document did. Second, recall timing matters: cheap distilled context up front, expensive detail only when needed. This argues against retrieving raw transcript chunks as the default payload and for retrieving distilled artifacts (checkpoints, decisions) first, with transcripts as a drill-down. Caveat from search snippet: some conditions were run once and are directional; the setting is SWE-style task resolution, not "what did we decide" lookup.
