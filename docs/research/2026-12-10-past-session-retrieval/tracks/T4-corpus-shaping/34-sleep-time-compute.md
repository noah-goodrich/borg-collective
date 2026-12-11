# Sleep-time Compute: Beyond Inference Scaling at Test-time

- Citation: Kevin Lin, Charlie Snell, Yu Wang, Charles Packer, Sarah Wooders, Ion Stoica, Joseph E. Gonzalez. arXiv:2504.13171, 2025-04-17
- URL: https://arxiv.org/abs/2504.13171
- Accessed: 2026-12-10
- Perspective: academic (Letta-affiliated authors)

## Verbatim quotes

- Abstract: "sleep-time compute can reduce the amount of test-time compute needed to achieve the same accuracy by ~ 5x."
- Abstract: "the predictability of the user query to be well correlated with the efficacy of sleep-time compute."

## Relevance

Theoretical grounding for offline (between-session) digesting: precomputation pays off in proportion to how predictable future queries are. For session history, some queries are predictable (what was decided, which PR, what failed, what is next) and suit precomputed digests; arbitrary needle queries ("which session mentioned flag X") are not predictable and favour keeping raw text searchable. Tested on math reasoning tasks, not memory retrieval, so the transfer is by analogy.
