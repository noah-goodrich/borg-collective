# Zep: A Temporal Knowledge Graph Architecture for Agent Memory

- Citation: Preston Rasmussen, Pavlo Paliychuk, Travis Beauvais, Jack Ryan, Daniel Chalef. arXiv:2501.13956, 2025-01-20
- URL: https://arxiv.org/abs/2501.13956
- Accessed: 2026-12-10
- Perspective: academic / vendor (authors are Zep employees)

## Verbatim quotes

- Abstract: "Graphiti -- a temporally-aware knowledge graph engine that dynamically synthesizes both unstructured conversational data"
- Abstract: "Zep demonstrates superior performance (94.8% vs 93.4%)" (DMR benchmark vs MemGPT)
- Abstract: "accuracy improvements of up to 18.5% while simultaneously reducing response latency by 90%" (LongMemEval)

## Relevance

The leading example of temporal fact tiering: facts carry validity intervals and old facts are invalidated rather than deleted. Self-reported vendor numbers; competing vendor Mem0 reports Zep at 65.99% J on LoCoMo with a memory graph "in excess of 600k tokens" (card 12), and HaluMem (card 05) measures Zep with 62% update omission on its Long set. The transferable idea (supersession with dates instead of overwrite) does not require a graph database; it maps onto ADR-style "superseded by" status lines (card 19).
