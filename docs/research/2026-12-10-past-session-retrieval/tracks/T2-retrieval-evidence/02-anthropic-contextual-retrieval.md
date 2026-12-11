# Source: Anthropic, "Introducing Contextual Retrieval"

**Citation:** Anthropic. "Introducing Contextual Retrieval." Anthropic Engineering, September 19, 2024.
**URL:** https://www.anthropic.com/engineering/contextual-retrieval
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor (published experiment with numbers)
**Vendor interest:** Medium. The contextualization step costs one LLM call per chunk (Anthropic tokens); the post also promotes prompt caching.

## Verbatim quotes

Location: summary near top of post.

> This method can reduce the number of failed retrievals by 49%

Location: results section, reranking.

> reduced the top-20-chunk retrieval failure rate by 67%

Location: results, Contextual Embeddings alone.

> Contextual Embeddings reduced the top-20-chunk retrieval failure rate by 35%

Location: BM25 explanation.

> It's particularly effective for queries that include unique identifiers or technical terms.

Location: reranking section.

> We ran our tests with the Cohere reranker.

Location: "A note on simply using a longer prompt" section (opening portion of sentence; the sentence continues to say the whole knowledge base can go in the prompt).

> If your knowledge base is smaller than 200,000 tokens (about 500 pages of material),

Location: methodology.

> We experimented across various knowledge domains (codebases, fiction, ArXiv papers, Science Papers)

## Numbers (top-20 retrieval failure rate, from text)

- Baseline embeddings: 5.7%
- Contextual embeddings: 3.7% (-35%)
- Contextual embeddings + contextual BM25: 2.9% (-49%)
- Plus reranking: 1.9% (-67%)

## Relevance note

The strongest vendor-published quantification that hybrid lexical + dense + rerank beats either alone. Two caveats: the metric is retrieval failure in the top 20 chunks, not end-to-end answer quality, and the corpora were documents, not chat transcripts. The post itself sets a size threshold (about 200k tokens) below which it says to skip retrieval and put everything in the prompt. It also says BM25 is what catches exact identifiers (error codes, names), which is the grep-like strength.
