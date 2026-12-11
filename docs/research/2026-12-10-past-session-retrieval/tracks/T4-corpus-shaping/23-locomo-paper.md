# LoCoMo: Evaluating Very Long-Term Conversational Memory of LLM Agents

- Citation: Adyasha Maharana, Dong-Ho Lee, Sergey Tulyakov, Mohit Bansal, Francesco Barbieri, Yuwei Fang. arXiv:2402.17753, 2024-02; ACL 2024
- URL: https://arxiv.org/html/2402.17753
- Accessed: 2026-12-10
- Perspective: academic

## Verbatim quotes

- RAG results: "RAG is effective when conversations are stored as observations."
- RAG results: "using session summaries as context does not significantly improve the performance despite high recall accuracies."
- RAG results: "likely due to loss of information during the conversion of dialogs to summaries."

## Key numbers (Table 3, GPT-3.5-turbo-16k, overall F1, as extracted)

- Raw dialogs top-5: 31.7 (peak 34.8 at top-50)
- Observations (extracted assertions) top-5: 41.4
- Session summaries top-5: 32.5

## Relevance

A clean three-way comparison of retrieval units over multi-session history. Session-level summaries retrieved well (high recall) but answered poorly, attributed to information loss; atomic extracted observations beat both summaries and raw dialog. Distinguishes two kinds of derived artifact: a prose session summary (loses needles) versus fine-grained, assertion-level extracts (helped). For session corpora this suggests digests built as lists of atomic, dated, pointer-carrying statements outperform narrative summaries. Contrasts with card 21, which found raw chunks matched extraction under newer retrieval methods.
