# Source Record: coding-agent-search (cass) README

- **Full citation:** Emanuel, Jeffrey (Dicklesworthstone). "coding_agent_session_search (cass)" GitHub README; crates.io `coding-agent-search` (0.4.6 to 0.6.9 versions listed on docs.rs). Read 2026-12-10.
- **URL:** https://github.com/Dicklesworthstone/coding_agent_session_search ; https://raw.githubusercontent.com/Dicklesworthstone/coding_agent_session_search/main/README.md
- **Date accessed:** 2026-12-10
- **Evidence level:** project documentation (self-reported)
- **Perspective:** practitioner
- **Track:** T1 local index engines

## Verified Quote(s)

Only the first 100k of ~297k characters of the README were read.

1. "unified, high-performance TUI to index and search your local coding agent history" (README description as surfaced by search)
2. "purpose-built full-text search engine"
3. "Quill's BM25 implementation with prefix matching" (Search Modes)
4. "frankensearch's pure-Rust native MiniLM implementation with local safetensors weights" (Optional Semantic Search)
5. "The deterministic hash embedder is available only when explicitly selected"
6. "commits changes atomically" (Zero-Stall Updates)

Facts (not quotes): Claude Code sessions read from `~/.claude/projects` ("Session JSONL"); SQLite is the source of truth inside cass and lexical/semantic assets are rebuildable from it; engine query "Sub-60ms", but a one-shot `cass search --robot` takes about a second on a ~10 GB archive for open and integrity preflight; filters for agent, workspace, source, time (`--days`, `--since/--until`); `--robot`/`--json` output with data on stdout; README warns bare `cass` launches a TUI; install via curl script, Homebrew tap with Apple Silicon tarballs, or cargo with a pinned nightly; license badge "MIT+OpenAI/Anthropic Rider". The README's Tantivy history appears in an FTS repair section; earlier versions and third-party descriptions say Tantivy.

## Key finding

cass is a working, purpose-built answer to "search all my coding-agent transcripts": one Rust binary, incremental indexing, BM25 plus optional MiniLM hybrid, agent-safe JSON mode, date and workspace filters. Contrary to the "files are the source of truth" constraint, cass ingests transcripts into its own SQLite store, which then becomes the source of truth for its derived indexes (it is still rebuildable from the transcript files, so it remains a disposable cache in practice). The engine is fast; the per-invocation cost (~1 s on 10 GB) is dominated by startup checks. Its very large README and fast version churn (0.4 to 0.6 in months) signal an active but moving target; the license rider needs reading before adoption.

Access status: live (partial read)
