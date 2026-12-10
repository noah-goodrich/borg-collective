# Goal-Directed Search Outperforms Goal-Agnostic Memory Compression in Long-Context Memory Tasks

- Citation: Yicong Zheng, Kevin L. McKee, Thomas Miconi, Zacharie Bugaud, Mick van Gelderen, Jed McCaleb. arXiv:2511.21726, 2025-11-20
- URL: https://arxiv.org/abs/2511.21726
- Accessed: 2026-12-10
- Perspective: academic; contrarian/falsification

## Verbatim quotes

- Abstract: "compression is lossy, and a predefined compression algorithm will not fit all raw data distributions."
- Abstract: "a simple search method applied to raw data outperforms goal-agnostic and biased compression algorithms."
- Abstract: "outperformed all other biased memory compression approaches and also the full-context baseline."

## Relevance

Names the exact failure of session-end digests: a summary is written before the future question is known (goal-agnostic), so it cannot know which detail will be the needle. Their RL-trained search agent over uncompressed history beat compression baselines and full context on LoCoMo. Implication: shaping should make raw history searchable (structure, metadata, chunk boundaries) rather than replace it with pre-decided summaries. Preprint; uses a trained 7B model, LoCoMo-based.
