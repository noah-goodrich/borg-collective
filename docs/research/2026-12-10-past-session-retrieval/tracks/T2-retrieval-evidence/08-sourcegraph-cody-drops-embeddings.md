# Source: Sourcegraph, "How Cody understands your codebase"

**Citation:** Isken, Alex. Sourcegraph blog, February 15, 2024.
**URL:** https://sourcegraph.com/blog/how-cody-understands-your-codebase
**Related:** https://github.com/sourcegraph/cody/pull/2879 (removes remote embeddings)
**Date accessed:** 2026-12-10
**Perspective category:** Institutional/vendor
**Vendor interest:** High. Sourcegraph's core product is a search engine; moving Cody onto it favors that product.

## Verbatim quotes

Location: reasons for moving off embeddings.

> Your code has to be sent to a 3rd party (OpenAI) for processing.

> searching vector databases for codebases with >100,000 repositories is complex and resource-intensive.

Location: replacement approach.

> requires zero additional config, and it scales to massive codebases.

Location: ranking.

> incorporates an adapted form of the BM25 ranking function

## Relevance note

A production retreat from embeddings to BM25-style lexical search, made for operational reasons (third-party processing, scale, admin overhead), not on published quality numbers. Shows the 2024 industry direction was lexical ranking (BM25), not raw grep: Sourcegraph kept ranking. No retrieval-quality comparison is reported.
