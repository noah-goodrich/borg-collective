# Source Record: asg017/sqlite-vec README

- **Full citation:** Garcia, Alex (asg017). "sqlite-vec" GitHub README. Read 2026-12-10.
- **URL:** https://github.com/asg017/sqlite-vec
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation
- **Perspective:** practitioner/vendor
- **Track:** T1 local index engines

## Verified Quote(s)

1. "An extremely small, "fast enough" vector search SQLite extension that runs anywhere!"
2. "sqlite-vec is a pre-v1, so expect breaking changes!"
3. "Store non-vector data in metadata, auxiliary, or partition key columns"
4. "runs anywhere SQLite runs (Linux/MacOS/Windows, in the browser with WASM, Raspberry Pis, etc.)"

Facts: the repository tree contains `sqlite-vec-diskann.c`, `sqlite-vec-ivf.c` and a `benchmarks-ann` directory, suggesting ANN work in progress; the README does not state ANN status (historically vec0 is brute-force KNN).

## Key finding

sqlite-vec lets vectors live in the same disposable SQLite file as an FTS5 index, with metadata and partition-key columns for filters such as repository or date. It is self-declared pre-v1 with breaking changes expected. At this corpus scale (low hundreds of thousands of chunks at most after normalization), brute-force KNN over 256 to 768 dimension vectors is in the "fast enough" range, but that is an inference, not a published number. On macOS the extension cannot be loaded from Apple's system SQLite or python.org Python (see t1-macos-sqlite-extensions.md).

Access status: live
