# Source: Vocabulary mismatch (Furnas et al. 1987; Zhao & Callan 2010/2012)

**Citation (primary):** Furnas, G. W.; Landauer, T. K.; Gomez, L. M.; Dumais, S. T. "The vocabulary problem in human-system communication." Communications of the ACM 30(11), November 1987.
**Primary URL (HTTP 403 to fetcher):** https://cacm.acm.org/research/the-vocabulary-problem-in-human-system-communication
**Secondary URL used for quotes:** https://en.wikipedia.org/wiki/Vocabulary_mismatch
**Date accessed:** 2026-12-10
**Perspective category:** Academic (classic IR / HCI)
**Vendor interest:** None.
**Quote provenance warning:** quotes are from the Wikipedia summary, not the papers. The CACM abstract figure ("probability <0.20" that two people favor the same term, in all five domains studied) came from a search-result snippet and should be checked against the paper.

## Verbatim quotes (Wikipedia, "Vocabulary mismatch")

> on average 80% of the times different people (experts in the same field) will name the same thing differently

> There are usually tens of possible names that can be attributed to the same thing

> an average query term fails to appear in 30-40% of the documents that are relevant to the user query

> improve retrieval performance by 50-300% over unexpanded keyword queries

## Relevance note

The quantified basis for grep's failure mode. Different people (or the same person months apart) pick the same word for a thing less than about 20% of the time, and an average query term is absent from 30-40% of relevant documents. For "why did we drop Z", the session that dropped Z may never use the word the later query uses. Query expansion is the classic remedy (reported 50-300% gains over unexpanded keyword queries in Zhao & Callan's work); an LLM agent issuing several grep variants is a form of query expansion. No source found that measures this mismatch rate on coding-agent transcripts specifically.
