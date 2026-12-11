# RAPTOR: Recursive Abstractive Processing for Tree-Organized Retrieval

- Citation: Parth Sarthi, Salman Abdullah, Aditi Tuli, Shubh Khanna, Anna Goldie, Christopher D. Manning. arXiv:2401.18059, 2024-01-31; ICLR 2024
- URL: https://arxiv.org/html/2401.18059
- Accessed: 2026-12-10
- Perspective: academic

## Verbatim quotes

- Abstract: "we can improve the best performance on the QuALITY benchmark by 20% in absolute accuracy."
- Hallucination analysis (main text): "about 4% of the summaries contained minor hallucinations."
- Appendix: "Out of the 150 nodes sampled, 4% (6 nodes) contained some form of hallucination."
- Main text: "These did not propagate to parent nodes and had no discernible impact on question-answering tasks."
- Querying: "The collapsed tree approach consistently performs better."
- Cost: "The system scales linearly in terms of both build time and token expenditure"
- Compression: "indicating a 72% compression rate."

## Relevance

Evidence that hierarchical summaries help for questions needing synthesis across a long document, and a rare measured summary-hallucination rate (4% of nodes, n=150). Important nuance: the winning retrieval mode ("collapsed tree") searches all levels at once, leaves (raw chunks) included, rather than walking down from the top; the tree adds keys without removing raw text. Summary hallucinations did not visibly affect QA because raw leaves remained retrievable. Domain is single long documents (QuALITY, NarrativeQA, QASPER), not agent session logs.
