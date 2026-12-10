# Source Record: BeaconBay/ck README

- **Full citation:** BeaconBay, "ck (seek)" GitHub README; crate `ck-search`. Read 2026-12-10.
- **URL:** https://github.com/BeaconBay/ck
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation (self-reported)
- **Perspective:** practitioner
- **Track:** T1 local index engines

## Verified Quote(s)

1. "ck (seek) finds code by meaning, not just keywords."
2. "Local first semantic and hybrid BM25 grep / search tool for use by AI and humans!" (About)

Facts (not quotes): modes `--sem`, `--hybrid` (RRF), grep-compatible regex; models bge-small (default, 400-token chunks), mxbai-xsmall, nomic-v1.5, jina-code; index in a `.ck/` directory beside the code (`embeddings.json`, `ann_index.bin`, `tantivy_index/`), relocatable with `CK_INDEX_DIR`; blake3 chunk hashing so only changed chunks are re-embedded; MCP via `ck --serve` with semantic_search, regex_search, hybrid_search, index_status, reindex; `--jsonl` output recommended for agents; install `cargo install ck-search` (Homebrew "In development"); roadmap version labels inconsistent.

## Key finding

ck is a single Rust binary combining Tantivy BM25, local embeddings and grep-compatible syntax, with an MCP server and incremental chunk-hash re-embedding. Designed for code repositories; JSONL transcripts would be chunked as generic text, so their JSON envelope would be embedded as noise unless pre-normalized. By default it writes its index inside the searched tree (`.ck/`), which violates "index lives outside the source of truth" unless `CK_INDEX_DIR` is set.

Access status: live
