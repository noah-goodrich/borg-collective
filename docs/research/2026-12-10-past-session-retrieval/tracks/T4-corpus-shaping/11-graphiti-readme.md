# Graphiti README (getzep/graphiti)

- Citation: Zep, Graphiti repository README
- URL: https://github.com/getzep/graphiti
- Accessed: 2026-12-10
- Perspective: practitioner / vendor (open source)

## Verbatim quotes

- "Facts have validity windows. When information changes, old facts are invalidated — not deleted."
- "Every entity and relationship traces back to the episodes (raw data) that produced it."
- Comparison table: "Explicit bi-temporal tracking with automatic fact invalidation"
- "You supply the graph database, LLM, and embedder, and you build the service around it"
- "Bring your own: Neo4j, FalkorDB, Amazon Neptune, or Relate"

## Relevance

Two portable design principles from the most sophisticated temporal-memory system: (1) supersede, don't overwrite (keep history, mark validity); (2) every derived fact keeps provenance back to the raw episode. Both are achievable with plain files (frontmatter dates, "superseded_by" fields, a pointer to transcript path + line). The infrastructure requirement (graph DB + LLM + embedder + a service) is the moving-parts cost that the 2026-08 retired Postgres/pgvector service already paid.
