# HaluMem: Evaluating Hallucinations in Memory Systems of Agents

- Citation: Ding Chen, Simin Niu, Kehang Li, Peng Liu, Xiangping Zheng, Bo Tang, Xinchi Li, Feiyu Xiong, Zhiyu Li. arXiv:2511.03506, v1 2025-11-05, v3 2026-01-05 (README states accepted to EMNLP 2026)
- URL: https://arxiv.org/abs/2511.03506 (results: https://arxiv.org/html/2511.03506v3)
- Accessed: 2026-12-10
- Perspective: academic (falsification evidence)

## Verbatim quotes

- Abstract: "the first operation level hallucination evaluation benchmark tailored to memory systems"
- Results, extraction: "except for MemOS, all systems achieve recall (R) rates below 60%"
- Results, extraction: "all systems have accuracy (Acc.) below 62%"
- Results, updating: "most systems suffer omission rates above 50%"
- Results, QA: "all systems achieve answer accuracies below 70%"
- Results: "most memory systems perform worse on HaluMem-Long than on HaluMem-Medium"

## Key numbers (Table 3, as extracted)

- Update omission, Long: Mem0 98.51%, Mem0-Graph 98.40%, Memobase 95.38%, Supermemory 82.42%, Zep 62.14%, MemOS 34.47%
- QA correct, Long: Mem0 28.11%, Zep 50.19%, Supermemory 53.77%, MemOS 64.44%
- Update hallucination rates are all below 2%; the dominant failure is omission, not fabrication.

## Relevance

Strongest direct falsification of "maintain an extracted memory store": production memory systems lose most facts at extraction and fail to apply most updates, and get worse as the history grows (Long vs Medium). The error mode that dominates is omission (the needle is never written), which is precisely the "lossy compression drops the detail later needed" risk. Caveat: the top-scoring system (MemOS) comes from MemTensor, an author affiliation, so its standing is not independent.
