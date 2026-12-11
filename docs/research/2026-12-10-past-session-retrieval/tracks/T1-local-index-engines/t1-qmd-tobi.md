# Source Record: tobi/qmd (Query Markup Documents) README

- **Full citation:** Lütke, Tobias, et al. "qmd" GitHub repository README; npm package @tobilu/qmd (2.9.0 seen on unpkg). Read 2026-12-10.
- **URL:** https://github.com/tobi/qmd ; https://unpkg.com/@tobilu/qmd@2.9.0/README.md
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation (self-reported)
- **Perspective:** practitioner
- **Track:** T1 local index engines

## Verified Quote(s)

1. "An on-device search engine for everything you need to remember."
2. "QMD combines BM25 full-text search, vector semantic search, and LLM re-ranking"
3. "locally via node-llama-cpp with GGUF models."
4. "Documents are chunked into ~900-token pieces with 15% overlap using smart boundary detection:"
5. "Editing `index.yml` changes which directories and models QMD _uses_, but does not re-index on its own."
6. "Index your markdown notes, meeting transcripts, documentation, and knowledge bases."

Facts (not quotes, from the same README): FTS5 table `documents_fts` plus sqlite-vec; models embeddinggemma-300M-Q8_0 (~300 MB), qwen3-reranker-0.6b-q8_0 (~640 MB), qmd-query-expansion-1.7B-q4_k_m (~1.1 GB) cached in `~/.cache/qmd/models/`; default glob `**/*.md`, `--mask` overrides; `qmd update` reports new/updated/unchanged/removed by content hash; no file watcher mentioned; MCP tools `query`, `get`, `multi_get`, `status`, `metadata`; Node >= 22 or Bun >= 1.0; macOS needs `brew install sqlite` for extension loading; `--no-rerank` is "faster on CPU".

## Key finding

qmd is the closest off-the-shelf match to "markdown files stay canonical, SQLite index is a disposable cache": FTS5 BM25 for `qmd search`, sqlite-vec for `qmd vsearch`, RRF plus a local cross-encoder for `qmd query`, with CLI and MCP. Costs: a Node/Bun runtime, ~2 GB of GGUF models for the full hybrid path, brew SQLite on macOS, and manual `qmd update` (no watcher). It targets markdown; indexing raw transcripts would need them first converted to markdown (a normalizer step). Third-party review noted the HTTP MCP transport has no authentication (not verified first-hand).

Access status: live
