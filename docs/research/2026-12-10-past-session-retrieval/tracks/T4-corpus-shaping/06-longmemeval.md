# LongMemEval: Benchmarking Chat Assistants on Long-Term Interactive Memory

- Citation: Di Wu, Hongwei Wang, Wenhao Yu, Yuwei Zhang, Kai-Wei Chang, Dong Yu. arXiv:2410.10813, 2024-10-14 (v2 2025-03-04); ICLR 2025
- URL: https://arxiv.org/abs/2410.10813 (full text: https://arxiv.org/html/2410.10813)
- Accessed: 2026-12-10
- Perspective: academic

## Verbatim quotes

- Abstract: "showing a 30% accuracy drop on memorizing information across sustained interactions"
- Abstract: "we propose several memory design optimizations including session decomposition for value granularity"
- Abstract: "fact-augmented key expansion for indexing" ... "time-aware query expansion for refining the search scope"
- Section 5.2 (value): compressed values "negatively impacts QA performance due to information loss"
- Section 5.2 (exception): "fact decomposition consistently improves performance" (multi-session reasoning only)
- Section 5.3 (key): key expansion with facts "yielded an average improvement of 9.4% in recall@k and 5.4% in final accuracy across all models"
- Section 5.3: condensed forms used alone as keys "does not enhance the memory recall performance"
- Section 5.4: time-aware expansion "improves recall by an average of 11.3% when using rounds as the value"

## Relevance

The most design-relevant academic result for this track: separate the KEY (what you search) from the VALUE (what you read). Replacing raw values with summaries/facts loses information and lowers QA; adding extracted facts/summaries to the key while keeping the raw value as what is returned improves both recall and accuracy. Timestamp metadata used to narrow the search window helps temporal questions. Implies a digest should be an index entry that points at the verbatim transcript span, not a replacement for it.
